import CoreSpotlight
import Foundation
import LentaCore
import XCTest
@testable import Lenta

private actor FakeSpotlightBackend: SpotlightBackend {
    struct Log: Sendable {
        var clears = 0
        var writes: [[UUID]] = []
        var deletes: [[UUID]] = []
        var cards: [UUID: SpotlightRecord] = [:]
    }
    private(set) var log = Log()
    private var failClear = false
    private var failWrite = false
    private var pause = false
    private var continuation: CheckedContinuation<Void, Never>?

    func open() {}
    func failNextClear() { failClear = true }
    func failNextWrite() { failWrite = true }
    func pauseNextWrite() { pause = true }
    var paused: Bool { continuation != nil }
    func resume() { continuation?.resume(); continuation = nil }

    func clear() throws {
        log.clears += 1
        if failClear { failClear = false; throw CocoaError(.fileWriteUnknown) }
        log.cards.removeAll()
    }

    func delete(_ ids: [UUID]) {
        log.deletes.append(ids)
        for id in ids { log.cards.removeValue(forKey: id) }
    }

    func index(_ records: [SpotlightRecord]) async throws {
        if pause {
            pause = false
            await withCheckedContinuation { continuation = $0 }
        }
        log.writes.append(records.map(\.id))
        for record in records { log.cards[record.id] = record }
        // A failed call may already have applied some changes.
        if failWrite { failWrite = false; throw CocoaError(.fileWriteUnknown) }
    }
}

@MainActor private final class SpotlightFixture {
    let backend = FakeSpotlightBackend()
    var replica = Replica(device: "local")
    var recognized: [UUID: LocalTextIndex.Entry] = [:]
    var unavailable = false
    var reads = 0
    let defaults: UserDefaults
    var store: LocalSecretStore?

    init(_ test: XCTestCase) {
        let suite = "SpotlightIndexTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
        test.addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    }

    func useTemporaryStore(_ test: XCTestCase) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        store = try LocalSecretStore(directory: directory)
    }

    func makeIndex(supported: Bool = true) -> SpotlightIndex {
        let index = SpotlightIndex(defaults: defaults, backend: backend, supported: supported)
        index.snapshot = {
            self.reads += 1
            guard !self.unavailable else { return nil }
            return SpotlightIndex.Snapshot(clips: self.replica.clips, deviceID: self.replica.device,
                                           recognized: self.recognized)
        }
        if store != nil { index.checkpointStore = { self.store } }
        return index
    }

    @discardableResult func add(_ text: String = "Sample", remote: Bool = false) -> UUID {
        let id = UUID()
        let content = ClipContent(kind: .text, text: text, source: "source", deviceName: "local", fingerprint: "fp")
        if remote {
            var other = Replica(device: "other")
            replica.apply(other.make(.insert(content), clipID: id))
        } else { replica.make(.insert(content), clipID: id) }
        return id
    }
}

final class SpotlightIndexTests: XCTestCase {
    func testIdentifiersAreStrictlyNamespacedAndCanonical() {
        let id = UUID()
        let valid = SpotlightIndex.identifier(for: id)
        XCTAssertEqual(SpotlightIndex.clipID(from: valid), id)
        XCTAssertEqual(SpotlightIndex.identifier(for: id), valid)
        for bad in ["", id.uuidString, "foreign:" + id.uuidString, "x" + valid, valid + "\0", valid + "/extra",
                    String(valid.dropLast()) + "!", String(repeating: "x", count: 8000)] {
            XCTAssertNil(SpotlightIndex.clipID(from: bad))
        }
    }

    func testProjectionBoundsUTF8AndDoesNotIncludeFilesSourcesOrStaleOCR() throws {
        var replica = Replica(device: "fixture")
        let id = UUID()
        let link = "https://example.com/visible"
        var content = ClipContent(kind: .link, text: String(repeating: "あ", count: 4000), source: "private",
            deviceName: "private", fingerprint: "current", representations: [
                "public.url": Data(link.utf8), "public.file-url": Data("file:///private".utf8),
                "public.png": Data("private".utf8)
            ], fileName: "private")
        replica.make(.insert(content), clipID: id)
        replica.make(.title(String(repeating: "★", count: 200)), clipID: id)
        let ocr = LocalTextIndex.Entry(fingerprint: "current", text: String(repeating: "✓", count: 4000), formatVersion: 2)
        let record = try XCTUnwrap(SpotlightRecord(replica.clips[id]!, recognized: ocr))
        XCTAssertLessThanOrEqual(record.title.utf8.count, 256)
        XCTAssertLessThanOrEqual(record.text.utf8.count, 8192 + 4096 + link.utf8.count + 2)
        XCTAssertTrue(record.text.contains(link))
        XCTAssertTrue(record.text.contains("✓"))
        XCTAssertFalse(record.text.contains("private"))
        let attributes = record.attributes
        XCTAssertEqual(attributes.title, record.title)
        XCTAssertEqual(attributes.displayName, record.title)
        XCTAssertEqual(attributes.contentDescription, record.text)
        XCTAssertEqual(attributes.textContent, record.text)
        XCTAssertNil(attributes.contentURL)
        XCTAssertNil(attributes.thumbnailData)
        XCTAssertFalse((record.text + record.title).contains("�"))

        content.fingerprint = "different"
        content.representations["public.url"] = Data(("https://example.com/" + String(repeating: "x", count: 3000)).utf8)
        replica.make(.insert(content), clipID: id)
        let edited = try XCTUnwrap(SpotlightRecord(replica.clips[id]!, recognized: ocr))
        XCTAssertFalse(edited.text.contains("example.com"))
        XCTAssertFalse(edited.text.contains("✓"))
    }

    @MainActor func testOptInScopesAndLiveAuthorization() async {
        let f = SpotlightFixture(self)
        let local = f.add(), remote = f.add(remote: true)
        f.replica.make(.favorite(true), clipID: remote)
        let index = f.makeIndex()
        index.start()
        index.reconcile()
        index.reconcile(id: local)
        await index.finish()
        XCTAssertFalse(index.enabled)
        XCTAssertEqual(index.scope, .local)
        XCTAssertEqual(f.reads, 0)
        var log = await f.backend.log
        XCTAssertEqual(log.clears, 0)
        XCTAssertTrue(log.writes.isEmpty)
        index.setEnabled(true)
        await index.finish()
        log = await f.backend.log
        XCTAssertEqual(Set(log.cards.keys), [local])
        XCTAssertFalse(index.allows(f.replica.clips[remote]!, deviceID: "local"))

        index.setScope(.allDevices)
        await index.finish()
        log = await f.backend.log
        XCTAssertEqual(Set(log.cards.keys), [local, remote])
        index.setScope(.favorites)
        XCTAssertFalse(index.allows(f.replica.clips[local]!, deviceID: "local"))
        await index.finish()
        log = await f.backend.log
        XCTAssertEqual(Set(log.cards.keys), [remote])
        XCTAssertTrue(f.makeIndex().enabled)
        XCTAssertEqual(f.makeIndex().scope, .favorites)
        f.replica.make(.favorite(false), clipID: remote)
        index.reconcile(id: remote)
        await index.finish()
        log = await f.backend.log
        XCTAssertTrue(log.cards.isEmpty)
        XCTAssertEqual(log.deletes.last, [remote])

        let unsupported = f.makeIndex(supported: false)
        unsupported.start()
        unsupported.setEnabled(true)
        unsupported.reconcile()
        await unsupported.finish()
        XCTAssertFalse(unsupported.enabled)
        let after = await f.backend.log
        XCTAssertEqual(after.clears, log.clears)
    }

    @MainActor func testBatchesOnlyWriteChangedCardsAndDeleteMissingIDs() async {
        let f = SpotlightFixture(self)
        let count = SpotlightIndex.batchSize * 2 + 1
        let ids = (0..<count).map { f.add("card \($0)") }
        let index = f.makeIndex()
        index.start()
        index.setEnabled(true)
        await index.finish()
        var log = await f.backend.log
        XCTAssertEqual(log.cards.count, count)
        XCTAssertEqual(log.writes.map(\.count), [SpotlightIndex.batchSize, SpotlightIndex.batchSize, 1])
        let first = ids[0], second = ids[1]
        f.replica.make(.title("Renamed"), clipID: first)
        f.replica.make(.touch(Date()), clipID: second)
        index.reconcile(id: first)
        index.reconcile(id: second)
        await index.finish()
        log = await f.backend.log
        XCTAssertEqual(log.writes.count, 4)
        XCTAssertEqual(log.writes.last, [first])
        XCTAssertEqual(log.cards[first]?.title, "Renamed")

        f.recognized[first] = .init(fingerprint: "fp", text: "OCR", formatVersion: 2)
        index.reconcile(id: first)
        await index.finish()
        log = await f.backend.log
        XCTAssertTrue(log.cards[first]?.text.contains("OCR") == true)
        f.recognized.removeAll()
        f.replica.make(.delete, clipID: second)
        index.reconcile()
        await index.finish()
        log = await f.backend.log
        XCTAssertFalse(log.cards[first]?.text.contains("OCR") == true)
        XCTAssertNil(log.cards[second])
        XCTAssertEqual(log.deletes.last, [second])
        XCTAssertEqual(log.clears, 1)

        f.replica = Replica(device: "replacement")
        index.reconcile()
        await index.finish()
        log = await f.backend.log
        XCTAssertTrue(log.cards.isEmpty)
        XCTAssertTrue(log.deletes.allSatisfy { $0.count <= SpotlightIndex.batchSize })
    }

    @MainActor func testDisableWaitsForOutstandingWriteAndDropsRemainingBatches() async throws {
        let f = SpotlightFixture(self)
        for _ in 0...SpotlightIndex.batchSize { f.add() }
        let index = f.makeIndex()
        await f.backend.pauseNextWrite()
        index.start()
        index.setEnabled(true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !(await f.backend.paused), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let paused = await f.backend.paused
        XCTAssertTrue(paused)
        index.setEnabled(false)
        XCTAssertFalse(index.enabled)
        XCTAssertTrue(index.hasPendingWork)
        await f.backend.resume()
        await index.finish()
        let log = await f.backend.log
        XCTAssertEqual(log.writes.count, 1)
        XCTAssertTrue(log.cards.isEmpty)
        XCTAssertFalse(index.hasPendingWork)
        XCTAssertNil(index.status)
    }

    @MainActor func testFailureRetryAndInterruptedDisableCleanUpWithoutReadingHistory() async {
        let f = SpotlightFixture(self)
        let id = f.add()
        let index = f.makeIndex()
        await f.backend.failNextWrite()
        index.start()
        index.setEnabled(true)
        await index.finish()
        XCTAssertTrue(index.canRetry)
        XCTAssertNotNil(index.status)
        index.retry()
        await index.finish()
        XCTAssertFalse(index.canRetry)
        XCTAssertNil(index.status)
        let reads = f.reads
        await f.backend.failNextClear()
        index.setEnabled(false)
        await index.finish()
        XCTAssertTrue(index.canRetry)
        XCTAssertFalse(index.allows(f.replica.clips[id]!, deviceID: "local"))
        var log = await f.backend.log
        XCTAssertNotNil(log.cards[id])
        let restarted = f.makeIndex()
        restarted.start()
        await restarted.finish()
        log = await f.backend.log
        XCTAssertTrue(log.cards.isEmpty)
        XCTAssertFalse(restarted.enabled)
        XCTAssertFalse(restarted.canRetry)
        XCTAssertEqual(reads, f.reads)
    }

    @MainActor func testSystemReindexRequestsRepairOnlyRequestedIDsAndAlwaysAcknowledge() async {
        let f = SpotlightFixture(self)
        let id = f.add(), unknown = UUID()
        f.add()
        let index = f.makeIndex()
        index.start()
        index.setEnabled(true)
        await index.finish()
        var replies = 0
        index.reindex(ids: [id, unknown]) { replies += 1 }
        await index.finish()
        var log = await f.backend.log
        XCTAssertEqual(replies, 1)
        XCTAssertEqual(log.clears, 1)
        XCTAssertEqual(log.writes.last, [id])
        XCTAssertEqual(log.deletes.last, [unknown])
        await f.backend.failNextWrite()
        index.reindex { replies += 1 }
        await index.finish()
        log = await f.backend.log
        XCTAssertEqual(log.clears, 2)
        XCTAssertTrue(index.canRetry)
        XCTAssertEqual(replies, 2)
        index.setEnabled(false)
        index.reindex { replies += 1 }
        await index.finish()
        XCTAssertEqual(replies, 3)
    }

    @MainActor func testUnavailableHistoryClearsAndRebuildsAfterRecovery() async {
        let f = SpotlightFixture(self)
        let id = f.add()
        let index = f.makeIndex()
        index.start()
        index.setEnabled(true)
        await index.finish()
        f.unavailable = true
        index.reconcile()
        await index.finish()
        var log = await f.backend.log
        XCTAssertTrue(log.cards.isEmpty)
        XCTAssertTrue(index.enabled)
        f.unavailable = false
        index.reconcile()
        await index.finish()
        log = await f.backend.log
        XCTAssertNotNil(log.cards[id])
    }

    @MainActor func testCleanRestartReusesEncryptedCheckpointAndImmediateDisableWins() async throws {
        let f = SpotlightFixture(self)
        try f.useTemporaryStore(self)
        let changed = f.add("private text"), removed = f.add()
        f.add("unchanged")
        let index = f.makeIndex()
        index.start()
        index.setEnabled(true)
        await index.finish()
        let checkpoint = try XCTUnwrap(f.store?.get("spotlight-checkpoint"))
        XCTAssertNil(checkpoint.range(of: Data("private text".utf8)))
        f.replica.make(.title("Edited"), clipID: changed)
        f.replica.make(.delete, clipID: removed)
        let restarted = f.makeIndex()
        restarted.start()
        await restarted.finish()
        var log = await f.backend.log
        XCTAssertEqual(log.clears, 1)
        XCTAssertEqual(log.writes.count, 2)
        XCTAssertEqual(log.writes.last, [changed])
        XCTAssertEqual(log.deletes.last, [removed])
        let disabled = f.makeIndex()
        disabled.start()
        disabled.setEnabled(false)
        await disabled.finish()
        log = await f.backend.log
        XCTAssertTrue(log.cards.isEmpty)
        XCTAssertNil(try f.store?.get("spotlight-checkpoint"))
    }

    @MainActor func testCorruptCheckpointFallsBackToFullRebuild() async throws {
        let f = SpotlightFixture(self)
        try f.useTemporaryStore(self)
        let current = f.add()
        let index = f.makeIndex()
        index.start()
        index.setEnabled(true)
        await index.finish()
        try f.store?.set(Data("malformed".utf8), account: "spotlight-checkpoint")
        let restarted = f.makeIndex()
        restarted.start()
        await restarted.finish()
        let log = await f.backend.log
        XCTAssertEqual(log.clears, 2)
        XCTAssertEqual(log.writes, [[current], [current]])
        XCTAssertNil(restarted.status)
    }
}
