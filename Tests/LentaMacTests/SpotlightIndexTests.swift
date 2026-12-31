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
    let suite: String
    let defaults: UserDefaults
    var store: LocalSecretStore?

    init(_ test: XCTestCase) {
        let suite = "SpotlightIndexTests." + UUID().uuidString
        self.suite = suite
        defaults = UserDefaults(suiteName: suite)!
        test.addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    }

    func useTemporaryStore(_ test: XCTestCase) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        store = try LocalSecretStore(directory: directory)
    }

    func makeIndex(supported: Bool = true) -> SpotlightIndex {
        let index = SpotlightIndex(defaults: defaults, backend: backend, supported: supported, persistentDomain: suite)
        index.snapshot = {
            self.reads += 1
            guard !self.unavailable else { return nil }
            return SpotlightIndex.Snapshot(clips: self.replica.clips, deviceID: self.replica.device,
                                           recognized: self.recognized)
        }
        if store != nil { index.checkpointStore = { self.unavailable ? nil : self.store } }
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

    func testFileLabelIsNotSearchTextButExplicitTitlesAndOCRRemain() throws {
        for kind in [ClipKind.image, .files] {
            var replica = Replica(device: "fixture")
            let id = UUID()
            let label = kind == .image ? "confidential.png" : "confidential.pdf"
            var content = ClipContent(kind: kind, text: label, source: "", deviceName: "",
                                      fingerprint: "fixture", fileName: label)
            replica.make(.insert(content), clipID: id)
            let blank = try XCTUnwrap(SpotlightRecord(replica.clips[id]!, recognized: nil))
            XCTAssertTrue(blank.text.isEmpty)
            XCTAssertFalse(blank.title.contains(label))
            let hidden = SpotlightRecord.inputDigest(content: content, name: nil, recognized: nil)
            content.fileName = nil
            XCTAssertNotEqual(hidden, SpotlightRecord.inputDigest(content: content, name: nil, recognized: nil))
            replica.make(.title("Example"), clipID: id)
            let ocr = LocalTextIndex.Entry(fingerprint: "fixture", text: "Sample", formatVersion: 2)
            let record = try XCTUnwrap(SpotlightRecord(replica.clips[id]!, recognized: ocr))
            XCTAssertEqual(record.title, "Example")
            XCTAssertEqual(record.text, "Sample")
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

    func testLinkProjectionRemovesUserInfoBeforeTruncationAndKeepsOrdinaryText() throws {
        var replica = Replica(device: "local")
        let id = UUID()
        let body = "https://alice:" + String(repeating: "a", count: 8300) + "@example.org/body"
        let title = "https://bob:p%40ss@example.org/title"
        let extra = "http://carol:secret@example.org/extra"
        var content = ClipContent(kind: .link, text: body, source: "fixture", deviceName: "local",
                                  fingerprint: "fp", representations: ["public.url": Data(extra.utf8)])
        replica.make(.insert(content), clipID: id)
        let fallback = try XCTUnwrap(SpotlightRecord(replica.clips[id]!, recognized: nil))
        XCTAssertEqual(fallback.title, "https://example.org/body")
        XCTAssertEqual(fallback.text, "https://example.org/body\nhttp://example.org/extra")
        replica.make(.title(title), clipID: id)
        let record = try XCTUnwrap(SpotlightRecord(replica.clips[id]!, recognized: nil))
        XCTAssertEqual(record.title, "https://example.org/title")
        XCTAssertEqual(replica.clips[id]?.content?.value.text, body)
        XCTAssertEqual(replica.clips[id]?.title?.value, title)
        let oversized = "https://alice:" + String(repeating: "b", count: 17000) + "@example.org/long"
        content.text = oversized
        replica.make(.insert(content), clipID: id)
        replica.make(.title(oversized), clipID: id)
        let limited = try XCTUnwrap(SpotlightRecord(replica.clips[id]!, recognized: nil))
        XCTAssertEqual(limited.text, "http://example.org/extra")
        XCTAssertEqual(limited.title, "http://example.org/extra")
        content.kind = .text
        content.text = "Ordinary notes with " + extra
        replica.make(.insert(content), clipID: id)
        replica.make(.title(title), clipID: id)
        let plain = try XCTUnwrap(SpotlightRecord(replica.clips[id]!, recognized: nil))
        XCTAssertEqual(plain.text, "Ordinary notes with http://example.org/extra")
        XCTAssertEqual(plain.title, "https://example.org/title")
    }

    func testEmbeddedLinksInProseTitleAndOCR() throws {
        var replica = Replica(device: "local")
        let id = UUID()
        let body = "行 (https://a,b:p%40ss@example.org/path?secret=1#anchor), <http://example.org/b#secret> end"
        let title = "Read «https://user@example.com:8443/path%3Fpart?secret=2»"
        let ocr = LocalTextIndex.Entry(fingerprint: "fp", text: "Scan HTTPS://example.org/c?secret=3. Next", formatVersion: 2)
        replica.make(.insert(ClipContent(kind: .text, text: body, source: "fixture", deviceName: "local",
                                         fingerprint: "fp")), clipID: id)
        replica.make(.title(title), clipID: id)
        let clip = try XCTUnwrap(replica.clips[id])
        let record = try XCTUnwrap(SpotlightRecord(clip, recognized: ocr))
        XCTAssertEqual(record.title, "Read «https://example.com:8443/path%3Fpart»")
        XCTAssertEqual(record.text.lowercased(), "行 (https://example.org/path), <http://example.org/b> end\nscan https://example.org/c. next")
        XCTAssertEqual(clip.content?.value.text, body)
        XCTAssertEqual(clip.title?.value, title)
        XCTAssertTrue(ocr.text.contains("secret"))
    }

    func testUnicodeAndNULAroundLinksInTextTitleAndOCR() throws {
        var replica = Replica(device: "local")
        let id = UUID()
        let url = "https://alice:secret@example.org/path?query#fragment"
        let lead = "е\u{308} / 例：👩‍💻"
        let body = lead + "\0" + url
        let title = "A\u{301}\0" + url
        let ocr = LocalTextIndex.Entry(fingerprint: "fp", text: "👁️ " + url, formatVersion: 2)
        replica.make(.insert(ClipContent(kind: .text, text: body, source: "fixture",
                                         deviceName: "local", fingerprint: "fp")), clipID: id)
        replica.make(.title(title), clipID: id)
        let clip = try XCTUnwrap(replica.clips[id])
        let record = try XCTUnwrap(SpotlightRecord(clip, recognized: ocr))
        XCTAssertEqual(record.title, "A\u{301} https://example.org/path")
        XCTAssertEqual(record.text, lead + " https://example.org/path\n👁️ https://example.org/path")
    }

    func testIncompleteAuthorityAtScanBoundaryIsOmitted() throws {
        var replica = Replica(device: "local")
        let id = UUID()
        let body = "Keep https://secret:" + String(repeating: "x", count: 17000) + "@example.org"
        replica.make(.insert(ClipContent(kind: .text, text: body, source: "fixture", deviceName: "local",
                                         fingerprint: "fp")), clipID: id)
        let record = try XCTUnwrap(SpotlightRecord(replica.clips[id]!, recognized: nil))
        XCTAssertEqual(record.text, "Keep")
        XCTAssertEqual(record.title, "Keep")
    }

    func testWholeURLFieldsHideParametersAndFragmentsOnlyInSystemSearch() throws {
        var replica = Replica(device: "local")
        let id = UUID()
        let body = " https://a:b@example.org:8443/path%3Fpart?body=1#section "
        let name = "http://example.org/title?name=2"
        let extra = "https://example.org/extra#fragment"
        let ocr = LocalTextIndex.Entry(fingerprint: "fp", text: "https://example.org/ocr?key=3#part", formatVersion: 2)
        let content = ClipContent(kind: .link, text: body, source: "fixture", deviceName: "local",
                                  fingerprint: "fp", representations: ["public.url": Data(extra.utf8)])
        replica.make(.insert(content), clipID: id)
        replica.make(.title(name), clipID: id)
        let clip = try XCTUnwrap(replica.clips[id])
        let record = try XCTUnwrap(SpotlightRecord(clip, recognized: ocr))
        let attributes = record.attributes
        let expected = "https://example.org:8443/path%3Fpart\nhttps://example.org/extra\nhttps://example.org/ocr"
        XCTAssertEqual(attributes.title, "http://example.org/title")
        XCTAssertEqual(attributes.displayName, attributes.title)
        XCTAssertEqual(attributes.textContent, expected)
        XCTAssertEqual(attributes.contentDescription, expected)
        XCTAssertNil(attributes.contentURL)
        XCTAssertEqual(clip.content?.value.text, body)
        XCTAssertEqual(clip.content?.value.representations["public.url"], Data(extra.utf8))
        XCTAssertEqual(clip.title?.value, name)
        let notes = LocalTextIndex.Entry(fingerprint: "fp", text: "See " + extra, formatVersion: 2)
        XCTAssertTrue(try XCTUnwrap(SpotlightRecord(clip, recognized: notes)).text.hasSuffix("See https://example.org/extra"))
    }

    @MainActor func testSelectScopeBeforeFirstEnableAndBeforeReenable() async {
        let f = SpotlightFixture(self)
        let local = f.add(), favorite = f.add(remote: true)
        f.replica.make(.favorite(true), clipID: favorite)
        let index = f.makeIndex()
        index.start()
        index.setScope(.favorites)
        await index.finish()
        XCTAssertEqual(f.reads, 0)
        index.setEnabled(true)
        await index.finish()
        index.setEnabled(false)
        await index.finish()
        var log = await f.backend.log
        XCTAssertEqual(log.writes, [[favorite]])
        XCTAssertTrue(log.cards.isEmpty)
        index.setScope(.allDevices)
        let restarted = f.makeIndex()
        restarted.start()
        XCTAssertEqual(restarted.scope, .allDevices)
        restarted.setScope(.local)
        restarted.setEnabled(true)
        await restarted.finish()
        log = await f.backend.log
        XCTAssertEqual(log.writes, [[favorite], [local]])
        XCTAssertEqual(Set(log.cards.keys), [local])
    }

    @MainActor func testInheritedDefaultsCannotGrantAccessOrSupplyMissingScope() async {
        let f = SpotlightFixture(self), inherited = SpotlightFixture(self)
        inherited.defaults.set(true, forKey: "search.spotlight.enabled")
        inherited.defaults.set("allDevices", forKey: "search.spotlight.scope")
        f.defaults.addSuite(named: inherited.suite)
        defer { f.defaults.removeSuite(named: inherited.suite) }
        XCTAssertTrue(f.defaults.bool(forKey: "search.spotlight.enabled"))
        f.add(remote: true)
        let index = f.makeIndex()
        index.start()
        await index.finish()
        XCTAssertFalse(index.enabled)
        XCTAssertEqual(index.scope, .local)
        XCTAssertEqual(f.reads, 0)
        index.setEnabled(true)
        await index.finish()
        XCTAssertEqual(f.defaults.persistentDomain(forName: f.suite)?["search.spotlight.scope"] as? String, "local")
        let log = await f.backend.log
        XCTAssertTrue(log.writes.isEmpty)
    }

    @MainActor func testLostOrInvalidScopeRevokesConsentAndRetriesCleanupAfterFailure() async {
        for scope in [nil, "invalid"] as [String?] {
            let f = SpotlightFixture(self)
            let id = f.add()
            let index = f.makeIndex()
            index.start()
            index.setEnabled(true)
            await index.finish()
            let reads = f.reads
            f.defaults.set(scope, forKey: "search.spotlight.scope")
            f.defaults.removeObject(forKey: "search.spotlight.needsCleanup")
            await f.backend.failNextClear()
            let invalid = f.makeIndex()
            invalid.start()
            await invalid.finish()
            XCTAssertFalse(invalid.enabled)
            XCTAssertTrue(invalid.canRetry)
            XCTAssertFalse(f.defaults.bool(forKey: "search.spotlight.enabled"))
            let retry = f.makeIndex()
            retry.start()
            await retry.finish()
            let log = await f.backend.log
            XCTAssertTrue(log.cards.isEmpty)
            XCTAssertEqual(log.writes, [[id]])
            XCTAssertEqual(f.reads, reads)
            XCTAssertFalse(f.defaults.bool(forKey: "search.spotlight.needsCleanup"))
        }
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

    @MainActor func testFailedWriteWaitsForRetryAndRebuildsFromLatestSnapshot() async {
        let f = SpotlightFixture(self)
        let first = f.add()
        let index = f.makeIndex()
        await f.backend.failNextWrite()
        index.start()
        index.setEnabled(true)
        await index.finish()
        XCTAssertTrue(index.canRetry)
        f.replica.make(.delete, clipID: first)
        let next = f.add()
        index.reconcile(id: first)
        index.reconcile(id: next)
        index.reconcile()
        await index.finish()
        var log = await f.backend.log
        XCTAssertTrue(index.canRetry)
        XCTAssertEqual(log.clears, 1)
        XCTAssertEqual(log.writes, [[first]])
        index.retry()
        await index.finish()
        log = await f.backend.log
        XCTAssertFalse(index.canRetry)
        XCTAssertEqual(log.clears, 2)
        XCTAssertEqual(Set(log.cards.keys), [next])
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

    @MainActor func testEncryptedMarkerRecoversAfterDefaultsResetAndFailedCleanup() async throws {
        let f = SpotlightFixture(self)
        try f.useTemporaryStore(self)
        let store = try XCTUnwrap(f.store)
        let id = f.add()
        let index = f.makeIndex()
        index.start()
        await index.finish()
        var log = await f.backend.log
        XCTAssertEqual(log.clears, 0)
        XCTAssertNil(try store.get("spotlight-dirty"))
        index.setEnabled(true)
        await index.finish()
        XCTAssertEqual(try store.get("spotlight-dirty"), Data([1]))
        let reads = f.reads
        f.defaults.removePersistentDomain(forName: f.suite)
        await f.backend.failNextClear()
        let interrupted = f.makeIndex()
        interrupted.start()
        await interrupted.finish()
        XCTAssertTrue(interrupted.canRetry)
        XCTAssertFalse(interrupted.enabled)
        XCTAssertEqual(try store.get("spotlight-dirty"), Data([1]))
        log = await f.backend.log
        XCTAssertNotNil(log.cards[id])
        f.defaults.removePersistentDomain(forName: f.suite)
        let recovered = f.makeIndex()
        recovered.start()
        await recovered.finish()
        log = await f.backend.log
        XCTAssertTrue(log.cards.isEmpty)
        XCTAssertEqual(log.writes, [[id]])
        XCTAssertEqual(f.reads, reads)
        XCTAssertNil(try store.get("spotlight-dirty"))
        XCTAssertNil(try store.get("spotlight-checkpoint"))
    }

    @MainActor func testDisabledIndexChecksMarkerWhenStorageRecovers() async throws {
        let f = SpotlightFixture(self)
        try f.useTemporaryStore(self)
        try f.store?.set(Data([1]), account: "spotlight-dirty")
        f.unavailable = true
        let index = f.makeIndex()
        index.start()
        await index.finish()
        var log = await f.backend.log
        XCTAssertEqual(log.clears, 0)
        f.unavailable = false
        index.reconcile()
        await index.finish()
        log = await f.backend.log
        XCTAssertEqual(log.clears, 1)
        XCTAssertTrue(log.writes.isEmpty)
        XCTAssertEqual(f.reads, 0)
        XCTAssertNil(try f.store?.get("spotlight-dirty"))
    }

    @MainActor func testMarkerWriteFailurePreventsSystemWriteUntilRetry() async throws {
        let f = SpotlightFixture(self)
        try f.useTemporaryStore(self)
        let store = try XCTUnwrap(f.store)
        let id = f.add()
        let index = f.makeIndex()
        index.start()
        let obstacle = store.directory.appendingPathComponent("spotlight-dirty.secret")
        try FileManager.default.createDirectory(at: obstacle, withIntermediateDirectories: false)
        index.setEnabled(true)
        await index.finish()
        var log = await f.backend.log
        XCTAssertTrue(index.canRetry)
        XCTAssertTrue(log.writes.isEmpty)
        try FileManager.default.removeItem(at: obstacle)
        index.retry()
        await index.finish()
        log = await f.backend.log
        XCTAssertEqual(log.writes, [[id]])
        XCTAssertEqual(try store.get("spotlight-dirty"), Data([1]))
        index.setEnabled(false)
        await index.finish()
        XCTAssertNil(try store.get("spotlight-dirty"))
        let clean = f.makeIndex()
        clean.start()
        await clean.finish()
        let final = await f.backend.log
        XCTAssertEqual(final.clears, log.clears + 1)
        XCTAssertTrue(final.cards.isEmpty)
        XCTAssertFalse(clean.enabled)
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
        XCTAssertFalse(index.hasPendingWork)
        await index.finish()
        XCTAssertEqual(try f.store?.get("spotlight-checkpoint"), checkpoint)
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

    @MainActor func testRestartChecksBodyURLAndOCRDespiteUnchangedFingerprint() async throws {
        let f = SpotlightFixture(self)
        try f.useTemporaryStore(self)
        let body = f.add("before"), scan = f.add("image"), link = UUID(), redacted = UUID()
        func address(_ path: String) -> ClipContent {
            .init(kind: .link, text: "Title", source: "Browser", deviceName: "Mac", fingerprint: "fp",
                  representations: ["public.url": Data("https://example.org/\(path)".utf8)])
        }
        f.replica.make(.insert(address("old")), clipID: link)
        f.replica.make(.insert(address("same?old")), clipID: redacted)
        f.recognized[scan] = .init(fingerprint: "fp", text: "previous", formatVersion: 2)
        let first = f.makeIndex()
        first.start()
        first.setEnabled(true)
        await first.finish()
        f.replica.make(.insert(.init(kind: .text, text: "after", source: "Notes", deviceName: "Mac",
                                     fingerprint: "fp")), clipID: body)
        f.replica.make(.insert(address("new")), clipID: link)
        f.replica.make(.insert(address("same?new")), clipID: redacted)
        f.recognized[scan] = .init(fingerprint: "fp", text: "current", formatVersion: 2)
        for _ in 0..<2 {
            let restarted = f.makeIndex()
            restarted.start()
            await restarted.finish()
            let log = await f.backend.log
            XCTAssertEqual(log.clears, 1)
            XCTAssertEqual(log.writes.count, 2)
            XCTAssertEqual(Set(log.writes.last ?? []), Set([body, scan, link]))
            XCTAssertEqual(log.cards[body]?.text, "after")
            XCTAssertEqual(log.cards[scan]?.text, "image\ncurrent")
            XCTAssertEqual(log.cards[link]?.text, "Title\nhttps://example.org/new")
            XCTAssertEqual(log.cards[redacted]?.text, "Title\nhttps://example.org/same")
        }
    }

    @MainActor func testPreviousProjectionClearsDomainOnceBeforeReusingNewProjection() async throws {
        try await checkProjectionUpgrade(from: 2)
    }

    @MainActor func testUnversionedCheckpointClearsDomainOnceBeforeReusingNewProjection() async throws {
        try await checkProjectionUpgrade(from: nil)
    }

    @MainActor private func checkProjectionUpgrade(from version: Int?) async throws {
        let f = SpotlightFixture(self)
        try f.useTemporaryStore(self)
        let id = f.add("HTTPS://example.org/path?query#fragment")
        let index = f.makeIndex()
        index.start()
        index.setEnabled(true)
        await index.finish()
        let store = try XCTUnwrap(f.store)
        let data = try XCTUnwrap(store.get("spotlight-checkpoint"))
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(legacy["projectionVersion"] as? Int, 3)
        if let version { legacy["projectionVersion"] = version }
        else { legacy.removeValue(forKey: "projectionVersion") }
        try store.set(JSONSerialization.data(withJSONObject: legacy), account: "spotlight-checkpoint")
        for _ in 0..<2 {
            let restarted = f.makeIndex()
            restarted.start()
            await restarted.finish()
            let log = await f.backend.log
            XCTAssertEqual(log.clears, 2)
            XCTAssertEqual(log.writes, [[id], [id]])
            XCTAssertEqual(log.cards[id]?.text.lowercased(), "https://example.org/path")
            XCTAssertEqual(log.cards[id]?.title, log.cards[id]?.text)
            XCTAssertNil(restarted.status)
        }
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

extension SpotlightIndexTests {
    @MainActor func testSpotlightPerformanceInMemory() async throws {
        guard ProcessInfo.processInfo.environment["LENTA_MEASURE_SPOTLIGHT"] == "1" else {
            throw XCTSkip("Set LENTA_MEASURE_SPOTLIGHT=1 to measure large synthetic histories")
        }
        for body in ["Sample", String(repeating: "a", count: 8192)] {
            try await measureSpotlight(body: body)
        }
    }

    @MainActor private func measureSpotlight(body: String) async throws {
        let count = 10_000
        let f = SpotlightFixture(self)
        try f.useTemporaryStore(self)
        let target = f.add(body)
        for _ in 1..<count { f.add(body) }
        let cold = f.makeIndex()
        cold.start()
        cold.reconcile(id: target)
        await cold.finish()
        let disabled = await f.backend.log
        XCTAssertEqual(f.reads, 0)
        XCTAssertEqual(disabled.clears, 0)
        XCTAssertTrue(disabled.writes.isEmpty && disabled.deletes.isEmpty)

        // finish() has a one-second quit budget. Time scans separately so a
        // slow scan cannot be mistaken for a successful checkpoint or restart.
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        @MainActor func waitForScan(_ index: SpotlightIndex) async throws {
            let deadline = now() + 60
            while index.status != nil && !index.canRetry && now() < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            XCTAssertNil(index.status)
            XCTAssertFalse(index.canRetry)
        }
        let start = now()
        cold.setEnabled(true)
        try await waitForScan(cold)
        let scanned = now()
        await cold.finish()
        let finished = now()
        let checkpointBytes = try XCTUnwrap(f.store?.get("spotlight-checkpoint")).count
        let coldWrites = await f.backend.log.writes
        XCTAssertEqual(coldWrites.reduce(0) { $0 + $1.count }, count)
        XCTAssertTrue(coldWrites.allSatisfy { $0.count <= SpotlightIndex.batchSize })

        let warm = f.makeIndex()
        let reopening = now()
        warm.start()
        try await waitForScan(warm)
        let reopened = now()
        let warmBatches = await f.backend.log.writes.count
        XCTAssertEqual(warmBatches, coldWrites.count)

        f.replica.make(.title("Edited"), clipID: target)
        let editing = now()
        warm.reconcile(id: target)
        // Measure delivery to the fake backend, excluding quit polling and saving.
        while await f.backend.log.writes.count == warmBatches && now() < editing + 5 {
            await Task.yield()
        }
        let edited = now()
        await warm.finish()
        let log = await f.backend.log
        XCTAssertEqual(log.clears, 1)
        XCTAssertTrue(log.deletes.isEmpty)
        XCTAssertEqual(log.cards.count, count)
        XCTAssertEqual(log.writes.count, coldWrites.count + 1)
        XCTAssertEqual(log.writes.last, [target])
        XCTAssertEqual(log.cards[target]?.title, "Edited")
        print("LENTA_SPOTLIGHT records=\(count) body_bytes=\(body.utf8.count) disabled_batches=\(disabled.writes.count) " +
              "cold_ms=\((scanned - start) * 1000) cold_batches=\(coldWrites.count) " +
              "finish_ms=\((finished - scanned) * 1000) checkpoint_bytes=\(checkpointBytes) " +
              "reopen_ms=\((reopened - reopening) * 1000) reopen_batches=\(warmBatches - coldWrites.count) " +
              "edit_ms=\((edited - editing) * 1000) edit_batches=\(log.writes.count - warmBatches)")
    }
}
