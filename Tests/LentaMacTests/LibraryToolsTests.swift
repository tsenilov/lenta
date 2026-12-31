import XCTest
import AppKit
import LentaCore
@testable import Lenta

final class LibraryToolsTests: XCTestCase {
    @MainActor func testOrdinaryCopyHistoryIsLIFOAndIgnoresInternalOrConcealedClipboard() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at:directory); pb.releaseGlobally() }
        let model = AppModel(testDirectory:directory,pasteboard:pb); model.paused = false
        func capture(_ text:String) { pb.clearContents(); pb.setString(text,forType:.string); model.capture(sourceApplication:nil) }
        capture("First"); capture("Second"); capture("First")
        let next = try XCTUnwrap(model.prepareNextSequenceEntry())
        XCTAssertEqual(model.sequenceTotal,3); XCTAssertEqual(model.replica.visible.count,2)
        XCTAssertEqual(model.nextSequenceClip?.content?.value.text,"First")
        XCTAssertTrue(model.copy(try XCTUnwrap(model.nextSequenceClip)))
        model.capture(sourceApplication:nil)
        XCTAssertEqual(model.prepareNextSequenceEntry(),next,"Own pasteboard writes do not restart the sequence")
        pb.clearContents(); pb.setString("Private",forType:.string)
        pb.setString("1",forType:NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")); model.capture(sourceApplication:nil)
        XCTAssertEqual(model.prepareNextSequenceEntry(),next)
        model.finishSequenceEntry(next.id); _ = model.prepareNextSequenceEntry()
        XCTAssertEqual(model.nextSequenceClip?.content?.value.text,"Second")
        model.paused = true; capture("Paused")
        XCTAssertEqual(model.sequenceRemaining,2); XCTAssertEqual(model.replica.visible.count,2)
    }

    @MainActor func testTransientClipboardItemSuppressesWholeCopy() async throws {
        let defaults = UserDefaults.standard
        let savedRecording = defaults.object(forKey: "recordingEnabled")
        let savedPause = defaults.object(forKey: "pauseUntil")
        defer {
            defaults.set(savedRecording, forKey: "recordingEnabled")
            defaults.set(savedPause, forKey: "pauseUntil")
        }
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let fileManager = FileManager.default

        for useAsync in [false, true] {
            let path = useAsync ? "captureAsync" : "capture"
            let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let board = NSPasteboard.withUniqueName()
            defer {
                board.releaseGlobally()
                try? fileManager.removeItem(at: directory)
            }
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            defaults.set(true, forKey: "recordingEnabled")
            defaults.removeObject(forKey: "pauseUntil")
            let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "transient-copy")

            @MainActor func capture() async {
                if useAsync {
                    await model.captureAsync(sourceApplication: nil)
                } else {
                    model.capture(sourceApplication: nil)
                }
            }

            let ordinary = NSPasteboardItem()
            let privateItem = NSPasteboardItem()
            XCTAssertTrue(ordinary.setString("ordinary part of mixed copy", forType: .string), path)
            XCTAssertTrue(privateItem.setString("transient part of mixed copy", forType: .string), path)
            XCTAssertTrue(privateItem.setString("1", forType: transient), path)
            board.clearContents()
            XCTAssertTrue(board.writeObjects([ordinary, privateItem]), path)
            XCTAssertEqual(board.pasteboardItems?.map { $0.types.contains(transient) }, [false, true], path)

            await capture()
            XCTAssertTrue(model.clips.isEmpty, path)

            let fresh = "new ordinary copy"
            board.clearContents()
            XCTAssertTrue(board.setString(fresh, forType: .string), path)
            await capture()
            await capture()
            XCTAssertEqual(model.clips.count, 1, path)
            XCTAssertEqual(model.clips.first?.content?.value.text, fresh, path)
        }
    }

    @MainActor func testLateSequenceCompletionAfterRestartKeepsNewOccurrence() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let model = AppModel(testDirectory:directory, pasteboard: isolatedPasteboard()), id = UUID()
        model.change(.insert(ClipContent(kind:.text,text:"Keep",source:"Test",deviceName:"Mac",fingerprint:"keep")),clip:id)
        let old = try XCTUnwrap(model.prepareNextSequenceEntry())
        model.restartPasteSequence(); let current = try XCTUnwrap(model.prepareNextSequenceEntry())
        model.finishSequenceEntry(old.id)
        XCTAssertEqual(model.prepareNextSequenceEntry(),current)
    }
    @MainActor func testEmptySequenceStartsWhenHistoryFirstBecomesAvailable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(testDirectory: directory, pasteboard: isolatedPasteboard())

        XCTAssertNil(model.prepareNextSequenceEntry())
        XCTAssertFalse(model.sequenceStarted)

        let first = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "First", source: "Test", deviceName: "Mac", fingerprint: "first")), clip: first)
        let entry = try XCTUnwrap(model.prepareNextSequenceEntry())
        XCTAssertEqual(entry.clipID, first)
        XCTAssertEqual(model.sequenceTotal, 1)

        model.finishSequenceEntry(entry.id)
        let second = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "Second", source: "Test", deviceName: "Mac", fingerprint: "second")), clip: second)
        XCTAssertNil(model.prepareNextSequenceEntry(), "A completed nonempty sequence stays exhausted")
        XCTAssertTrue(model.sequenceStarted)

        model.restartPasteSequence()
        XCTAssertEqual(model.prepareNextSequenceEntry()?.clipID, second)
    }
    @MainActor func testNonemptySequenceRemainsExhaustedAfterAllEntriesArePruned() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(testDirectory: directory, pasteboard: isolatedPasteboard())

        let first = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "First", source: "Test", deviceName: "Mac", fingerprint: "first")), clip: first)
        XCTAssertEqual(model.prepareNextSequenceEntry()?.clipID, first)
        model.change(.delete, clip: first)

        let second = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "Second", source: "Test", deviceName: "Mac", fingerprint: "second")), clip: second)
        XCTAssertNil(model.prepareNextSequenceEntry())
        XCTAssertTrue(model.sequenceStarted)
        XCTAssertEqual(model.sequenceTotal, 1)
        XCTAssertEqual(model.sequenceRemaining, 0)

        model.restartPasteSequence()
        XCTAssertEqual(model.prepareNextSequenceEntry()?.clipID, second)
    }
    @MainActor func testFailedCaptureDoesNotEnterSequentialHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at:directory); pb.releaseGlobally() }
        let model = AppModel(testDirectory:directory,pasteboard:pb); model.paused = false
        let journal = directory.appendingPathComponent("Local/Journal"), saved = directory.appendingPathComponent("SavedJournal")
        try FileManager.default.moveItem(at:journal,to:saved); try Data([0]).write(to:journal)
        pb.clearContents(); pb.setString("Unsaved",forType:.string); model.capture(sourceApplication:nil)
        XCTAssertNil(model.prepareNextSequenceEntry()); XCTAssertTrue(model.replica.visible.isEmpty)
        XCTAssertTrue(model.paused); XCTAssertNotNil(model.error)
    }
    @MainActor func testBatchCopyQueueAndFiltersPreserveOrderAndDeletedCards() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: directory); pb.releaseGlobally() }
        let model = AppModel(testDirectory: directory, pasteboard: pb), a = UUID(), b = UUID(), c = UUID()
        for (id, text) in [(a,"First"),(b,"Second"),(c,"Third")] {
            model.change(.insert(ClipContent(kind: .text, text: text, source: "Test", deviceName: "Mac", fingerprint: text, representations: ["public.utf8-plain-text":Data(text.utf8)])), clip: id)
        }
        XCTAssertEqual(model.clips.count, 3)
        model.selectCard(c); model.selectCard(a, modifiers: .shift)
        XCTAssertEqual(model.marked, Set([a,b,c]))
        XCTAssertTrue(model.copyMarked(plain: true))
        XCTAssertEqual(pb.string(forType: .string), "Third\n\nSecond\n\nFirst")
        let entry = try XCTUnwrap(model.prepareNextSequenceEntry()); XCTAssertEqual(entry.clipID,c)
        _ = model.copy(try XCTUnwrap(model.nextSequenceClip))
        XCTAssertEqual(model.prepareNextSequenceEntry(),entry,"Copy without delivery never advances")
        model.finishSequenceEntry(entry.id); _ = model.prepareNextSequenceEntry(); XCTAssertEqual(model.nextSequenceClip?.id,b)
        model.change(.delete,clip:b); _ = model.prepareNextSequenceEntry(); XCTAssertEqual(model.nextSequenceClip?.id,a)
        model.marked = Set([a,c]); model.changeMarked(.favorite(true))
        XCTAssertEqual(model.favoriteCount, 2); model.section = "Избранное"; XCTAssertEqual(model.clips.count, 2)
        model.filter.type = .images; XCTAssertTrue(model.clips.isEmpty)
        model.filter = ClipFilter(); XCTAssertEqual(model.clips.count, 2)
        model.query = "First"; XCTAssertEqual(model.clips.map(\.id), [a])
        model.query = ""; model.change(.delete, clip: a); XCTAssertEqual(model.clips.count, 1, "Cached search invalidates after mutation")
        let reloaded = AppModel(testDirectory: directory, pasteboard: isolatedPasteboard()); reloaded.section = "Избранное"; XCTAssertEqual(reloaded.clips.map(\.id), [c])
    }
}

extension LibraryToolsTests {
    @MainActor func testOptInOCRSearchIsLocalEncryptedAndRemovable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = UserDefaults.standard.object(forKey: "search.ocr.enabled")
        defer { try? FileManager.default.removeItem(at: directory); UserDefaults.standard.set(old, forKey: "search.ocr.enabled") }
        UserDefaults.standard.set(false, forKey: "search.ocr.enabled")
        let model = AppModel(testDirectory: directory, pasteboard: isolatedPasteboard()), id = UUID()
        let image = NSImage(size: NSSize(width: 600, height: 120)); image.lockFocus()
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 600, height: 120).fill()
        ("LENTA SEARCH 7429" as NSString).draw(at: NSPoint(x: 20, y: 35), withAttributes: [.font:NSFont.boldSystemFont(ofSize: 42), .foregroundColor:NSColor.black])
        image.unlockFocus()
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Image", source: "Test", deviceName: "Mac", fingerprint: "ocr", representations: ["public.png":png])), clip: id))
        XCTAssertTrue(model.library.visible.contains { $0.id == id && $0.content?.value.hasImages == true })
        model.query = "7429"; XCTAssertTrue(model.clips.isEmpty)
        model.textIndex.enabled = true; model.textIndex.schedule(model.library.visible)
        // Allow Vision to load its recognition model on a fresh Mac.
        for _ in 0..<900 { if model.textIndex.entries[id] != nil { break }; try await Task.sleep(nanoseconds: 100_000_000) }
        let recognized = try XCTUnwrap(model.textIndex.entries[id]?.text, model.textIndex.status)
        XCTAssertTrue(recognized.contains("7429"))
        XCTAssertEqual(model.clips.map(\.id), [id])
        try model.textIndex.flush()
        let data = try Data(contentsOf: directory.appendingPathComponent("Local/ocr-index.secret"))
        XCTAssertNil(String(data:data, encoding:.utf8)?.range(of: "7429"), "Derived text is encrypted on disk")
        model.textIndex.enabled = false; XCTAssertTrue(model.clips.isEmpty)
        try model.textIndex.clear(); XCTAssertTrue(model.textIndex.entries.isEmpty)
        XCTAssertEqual(model.replica.visible.count, 1, "Clearing derived data keeps the original")
    }
}


extension LibraryToolsTests {
    @MainActor func testBatchCollectionUsesRenamedIdentityAndSurvivesRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let model = AppModel(testDirectory:root, pasteboard: isolatedPasteboard(),deviceID:"batch"), ids = (0..<30).map { _ in UUID() }
        for id in ids { model.change(.insert(ClipContent(kind:.text,text:id.uuidString,source:"Test",deviceName:"Mac",fingerprint:id.uuidString)),clip:id) }
        try model.createCollection("Original",select:false)
        try model.renameCollection("Original",to:"Renamed")
        let identity = try XCTUnwrap(model.collectionIdentity("Renamed"))
        model.marked = Set(ids); model.changeMarked(.collection("Renamed"))
        XCTAssertTrue(model.marked.isEmpty)
        XCTAssertTrue(ids.allSatisfy { model.replica.clips[$0]?.collection?.value == identity })
        XCTAssertEqual(model.collections,["Renamed"])
        let reopened = AppModel(testDirectory:root, pasteboard: isolatedPasteboard(),deviceID:"batch"); reopened.section = "Renamed"
        XCTAssertEqual(Set(reopened.clips.map(\.id)),Set(ids))
    }
    @MainActor func testBatchWriteFailureKeepsSelectionAndExistingJournal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let model = AppModel(testDirectory:root, pasteboard: isolatedPasteboard(),deviceID:"batch"), a = UUID(), b = UUID()
        for id in [a,b] { model.change(.insert(ClipContent(kind:.text,text:"Keep",source:"Test",deviceName:"Mac",fingerprint:id.uuidString)),clip:id) }
        let journal = root.appendingPathComponent("Local/Journal"), parked = root.appendingPathComponent("SavedJournal")
        try FileManager.default.moveItem(at:journal,to:parked)
        try Data([0]).write(to:journal)
        defer { if FileManager.default.fileExists(atPath:parked.path) { try? FileManager.default.removeItem(at:journal); try? FileManager.default.moveItem(at:parked,to:journal) } }
        model.marked = Set([a,b]); model.changeMarked(.favorite(true))
        XCTAssertEqual(model.marked,Set([a,b])); XCTAssertNotNil(model.error)
        XCTAssertEqual(model.favoriteCount,0); XCTAssertEqual(model.replica.visible.count,2)
        try FileManager.default.removeItem(at:journal); try FileManager.default.moveItem(at:parked,to:journal)
        let reopened = AppModel(testDirectory:root, pasteboard: isolatedPasteboard(),deviceID:"batch")
        XCTAssertEqual(reopened.replica.visible.count,2); XCTAssertEqual(reopened.favoriteCount,0)
    }
}


extension LibraryToolsTests {
    @MainActor func testCompoundSearchAndUnchangedSyncPreserveRevisionButRemoteChangesInvalidate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let a = AppModel(testDirectory:root.appendingPathComponent("a"), pasteboard: isolatedPasteboard(),deviceID:"a"), b = AppModel(testDirectory:root.appendingPathComponent("b"), pasteboard: isolatedPasteboard(),deviceID:"b"), cloud = AccountCloud(), id = UUID()
        a.provider = cloud; b.provider = cloud; a.auth.connected = true; b.auth.connected = true
        a.change(.insert(ClipContent(kind:.image,text:"Image",source:"Test",deviceName:"Mac",fingerprint:"caption",representations:["public.png":Data([1])],additionalItems:[ClipItem(representations:[:],text:"Hidden caption 4731")])),clip:id)
        a.query = "4731"; XCTAssertEqual(a.clips.map(\.id),[id])
        for _ in 0..<3 { await a.synchronize(); await b.synchronize() }
        let revision = a.revision
        _ = a.library; _ = a.clips
        await a.synchronize(); XCTAssertEqual(a.revision,revision,"No new journal operations: preserve the metadata/search revision")
        b.change(.favorite(true),clip:id); await b.synchronize(); await a.synchronize()
        XCTAssertGreaterThan(a.revision,revision); XCTAssertEqual(a.favoriteCount,1)
        a.section = "Избранное"; XCTAssertEqual(a.clips.map(\.id),[id])
    }
}
