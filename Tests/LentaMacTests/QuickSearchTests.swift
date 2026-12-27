import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class QuickSearchTests: XCTestCase {
    @MainActor func testLegacyShortcutAndExplicitConflicts() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let binding = ShortcutAction.quickSearch.initial
        let keys = KeyboardShortcuts(defaults: defaults)
        XCTAssertThrowsError(try keys.set(binding, for: .favorites))
        XCTAssertThrowsError(try keys.set(ShortcutAction.open.initial, for: .quickSearch))
        XCTAssertThrowsError(try keys.set(KeyBinding(code: 9, modifiers: NSEvent.ModifierFlags.command.rawValue, key: "V"), for: .quickSearch))
        let legacy = [ShortcutAction.open.rawValue: binding]
        try KeyboardShortcuts.validate(legacy)
        try keys.replace(legacy)
        XCTAssertEqual(keys.binding(.open), binding)
        XCTAssertNotEqual(keys.binding(.quickSearch), binding)
        XCTAssertEqual(KeyboardShortcuts(defaults: defaults).custom, keys.custom)
    }

    func testScopedCandidatesPreserveGlobalOrderAndResultLimit() async {
        var local = Replica(device: "mac"), remote = Replica(device: "other")
        for i in 0..<240 {
            let id = UUID()
            let content = ClipContent(kind: .text, text: "hit", source: "Test", deviceName: "Mac",
                                      copiedAt: Date(timeIntervalSince1970: Double(i / 3)), fingerprint: String(i))
            if i.isMultiple(of: 2) { local.make(.insert(content), clipID: id) }
            else { local.apply(remote.make(.insert(content), clipID: id)) }
            if i.isMultiple(of: 3) { local.make(.favorite(true), clipID: id) }
            if i.isMultiple(of: 4) { local.make(.collection("saved"), clipID: id) }
        }
        let library = LibrarySnapshot(replica: local)
        let search = AppModel.TextSearch(query: "hit", recognized: [:])
        let scopes: [QuickSearch.Scope] = [.all, .favorites, .device("other"), .collection("saved"), .collection("gone")]
        for scope in scopes {
            let candidates = scope.candidates(in: library)
            XCTAssertEqual(candidates.map(\.id), library.visible.filter { scope.contains($0, filter: nil, now: Date()) }.map(\.id))
            let actual = await QuickSearch.results(candidates, matching: search, scope: scope)
            let expected = await QuickSearch.results(library.visible, matching: search, scope: scope)
            XCTAssertEqual(actual.map(\.id), expected.map(\.id))
        }
    }

    func testAcrossDevicesWithNamesAndOnlyFreshOCR() async {
        var local = Replica(device: "mac"), remote = Replica(device: "other")
        let scan = UUID(), note = UUID()
        local.make(.insert(.init(kind: .text, text: "hello", source: "Notes", deviceName: "Mac", fingerprint: "a")), clipID: note)
        local.make(.title("Invoice"), clipID: note)
        local.apply(remote.make(.insert(.init(kind: .image, text: "Scan", source: "Photos", deviceName: "Other", fingerprint: "b")), clipID: scan))
        let rows = LibrarySnapshot(replica: local).visible
        for fingerprint in ["b", "stale"] {
            let input = AppModel.TextSearch(query: "invoice", recognized: [scan: .init(fingerprint: fingerprint, text: "INVOICE", formatVersion: 2)])
            let results = await QuickSearch.results(rows, matching: input)
            XCTAssertEqual(Set(results.map(\.id)), fingerprint == "b" ? [scan, note] : [note])
        }
    }

    @MainActor func testReturningToCompletedQueryReplaysOCRDespiteCancelledScans() throws {
        let generation = UUID()
        func request(_ term: String) -> QuickSearch.Request {
            .init(term: term, scope: .all, rule: nil, available: true, revision: 1, indexGeneration: generation)
        }
        let a = request("invoice"), b = request("notes")
        let selection = QuickSelection()
        selection.completed = a
        let previousA = selection.beginScan(a)
        let cancelledB = selection.beginScan(b)
        XCTAssertFalse(selection.shouldIncludeImageNow(UUID(), for: b))
        let currentA = selection.beginScan(a)

        var replica = Replica(device: "local")
        let id = UUID()
        replica.make(.insert(.init(kind: .image, text: "scan", source: "Photos", deviceName: "Mac",
                                   fingerprint: "current")), clipID: id)
        let image = try XCTUnwrap(replica.clips[id])
        let entry = LocalTextIndex.Entry(fingerprint: "current", text: "Invoice", formatVersion: 2)
        XCTAssertFalse(selection.shouldIncludeImageNow(id, for: a))
        XCTAssertNil(selection.endScan(cancelledB))
        XCTAssertNil(selection.endScan(previousA))

        let indexed = try XCTUnwrap(selection.endScan(currentA))
        XCTAssertEqual(indexed, Set([id]))
        selection.replaceRows([], variant: nil, input: a)
        if indexed.contains(id) { selection.includeRecognizedImage(image, entry: entry, term: a.term) }
        XCTAssertEqual(selection.rows.map(\.id), [id])
        XCTAssertTrue(selection.shouldIncludeImageNow(id, for: a))
    }

    @MainActor func testLateOCRRespectsLimitOrderAndKeyboardSelection() async throws {
        var replica = Replica(device: "local")
        for offset in 0..<105 {
            replica.make(.insert(.init(kind: .text, text: "invoice", source: "Notes", deviceName: "Mac",
                                       copiedAt: Date(timeIntervalSince1970: Double(offset)), fingerprint: "\(offset)")),
                         clipID: UUID())
        }
        let scanID = UUID()
        replica.make(.insert(.init(kind: .image, text: "scan", source: "Photos", deviceName: "Mac",
                                   copiedAt: Date(timeIntervalSince1970: 200), fingerprint: "current")), clipID: scanID)
        let scan = try XCTUnwrap(replica.clips[scanID])
        let selection = QuickSelection()
        selection.rows = await QuickSearch.results(replica.visible, matching: .init(query: "invoice", recognized: [:]))
        XCTAssertEqual(selection.rows.count, 100)
        selection.move(99)
        let chosen = try XCTUnwrap(selection.id)
        XCTAssertEqual(chosen, selection.rows.last?.id)
        let entry = LocalTextIndex.Entry(fingerprint: "current", text: "INVOICE", formatVersion: 2)
        selection.includeRecognizedImage(scan, entry: entry, term: "invoice")
        selection.includeRecognizedImage(scan, entry: entry, term: "invoice")
        XCTAssertEqual(selection.rows.count, 100)
        XCTAssertEqual(selection.rows.first?.id, scanID)
        XCTAssertEqual(Set(selection.rows.map(\.id)).count, 100)
        XCTAssertEqual(selection.id, chosen)
        XCTAssertEqual(selection.rows.last?.id, chosen)
    }

    @MainActor func testLateOCRRejectsDeletedAndReplacedContentAndSelectsFirstMatch() throws {
        var replica = Replica(device: "local")
        let id = UUID()
        replica.make(.insert(.init(kind: .image, text: "scan", source: "Photos", deviceName: "Mac", fingerprint: "new")), clipID: id)
        let scan = try XCTUnwrap(replica.clips[id])
        let selection = QuickSelection()
        let entry = LocalTextIndex.Entry(fingerprint: "new", text: "Invoice", formatVersion: 2)
        var deleted = scan
        deleted.deleted = true
        selection.includeRecognizedImage(deleted, entry: entry, term: "invoice")
        selection.includeRecognizedImage(scan, entry: .init(fingerprint: "old", text: "Invoice", formatVersion: 2), term: "invoice")
        selection.includeRecognizedImage(scan, entry: entry, term: "other")
        selection.includeRecognizedImage(scan, entry: nil, term: "invoice")
        XCTAssertTrue(selection.rows.isEmpty)
        selection.includeRecognizedImage(scan, entry: entry, term: "invoice")
        XCTAssertEqual(selection.rows.map(\.id), [id])
        XCTAssertEqual(selection.id, id)
    }

    @MainActor func testManualPauseReplacesDeadlineWithoutResuming() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "pauseUntil"), enabled = defaults.object(forKey: "recordingEnabled")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            defaults.set(previous, forKey: "pauseUntil")
            defaults.set(enabled, forKey: "recordingEnabled")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "test")
        model.pauseFor(minutes: 5)
        XCTAssertNotNil(model.pauseUntil)
        model.pauseRecording(until: nil)
        XCTAssertFalse(model.resumeIfNeeded(now: .distantFuture))
        XCTAssertTrue(model.paused)
        XCTAssertNil(defaults.object(forKey: "pauseUntil"))
        XCTAssertFalse(defaults.bool(forKey: "recordingEnabled"))
        model.toggleRecording()
        XCTAssertFalse(model.paused)
    }

    func testTomorrowIsLocalMidnightOnLongDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        XCTAssertEqual(RecordingPause.tomorrow(now: now, calendar: calendar).timeIntervalSince(now), 25 * 3600)
    }
}
