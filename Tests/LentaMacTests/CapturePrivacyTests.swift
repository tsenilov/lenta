import Combine
import AppKit
import XCTest
import LentaCore
@testable import Lenta

@MainActor final class CapturePrivacyTests: XCTestCase {
    func testOpeningSurfacesRespectsPauseDenialAndDeduplication() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let suite = "org.lenta.open." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        var permitted = false
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "clipboard-open",
                             settingsDefaults: prefs, updateChannelEnabled: false, testClipboardAccess: { permitted })
        model.mouse.enabled = false
        model.paused = false
        model.start()
        defer { model.beginTermination(); model.mouse.stopForTermination() }
        func copy(_ text: String) {
            board.clearContents()
            XCTAssertTrue(board.setString(text, forType: .string))
            model.refreshClipboardOnOpen()
            model.refreshClipboardOnOpen()
        }
        copy("denied")
        for _ in 0..<50 where !model.clipboardAccessDenied { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.clipboardAccessDenied)
        permitted = true
        model.refreshClipboardOnOpen()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(model.library.visible.isEmpty)
        copy("visible")
        for _ in 0..<100 where model.library.visible.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let visible = try XCTUnwrap(model.library.visible.first)
        model.focusCard(visible.id)
        model.displayedShortcutIDs = [visible.id]
        copy("new")
        for _ in 0..<100 where model.library.visible.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        // A late capture must never redirect Return or an already drawn slot.
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [visible.id])
        XCTAssertNil(model.clipForShortcut(at: 0))
        model.resetResultSelection()
        XCTAssertEqual(model.focusedClip?.content?.value.text, "new")
        model.pauseRecording(until: nil)
        copy("paused")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.library.visible.compactMap { $0.content?.value.text }, ["new", "visible"])
        await model.prepareForTermination()
    }

    func testDeniedClipboardCopiesAreNotImportedWhenPermissionReturns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        var permitted = false
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "clipboard-permission-test",
                             testClipboardAccess: { permitted })
        model.paused = false
        board.clearContents()
        XCTAssertTrue(board.setString("denied copy", forType: .string))
        await model.captureAsync(sourceApplication: nil)
        XCTAssertTrue(model.clipboardAccessDenied)
        XCTAssertTrue(model.library.visible.isEmpty)

        permitted = true
        await model.captureAsync(sourceApplication: nil)
        XCTAssertFalse(model.clipboardAccessDenied)
        XCTAssertTrue(model.library.visible.isEmpty)
        board.clearContents()
        XCTAssertTrue(board.setString("new permitted copy", forType: .string))
        await model.captureAsync(sourceApplication: nil)
        XCTAssertEqual(model.library.visible.compactMap { $0.content?.value.text }, ["new permitted copy"])
        await model.prepareForTermination()
    }

    func testReadBatchSurvivesANewCopyButStopsForNewExclusions() async throws {
        for exclude in [false, true] {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: path) }
            let model = AppModel(testDirectory: path, pasteboard: board, deviceID: "test")
            model.paused = false
            let first = NSPasteboardItem(), second = NSPasteboardItem()
            first.setString("First", forType: .string)
            second.setString("Second", forType: .string)
            board.clearContents()
            XCTAssertTrue(board.writeObjects([first, second]))
            let subscription = model.$revision.dropFirst().prefix(1).sink { _ in
                board.clearContents()
                board.setString("Next", forType: .string)
                if exclude { model.excludedApps = "org.example.notes" }
            }
            await model.captureAsync(sourceApplication: nil)
            subscription.cancel()
            XCTAssertEqual(Set(model.library.visible.compactMap { $0.content?.value.text }),
                           exclude ? ["First"] : ["First", "Second"])
        }
    }

    func testCombinedBudgetCountsInlineAlternativesAndPreservesOrder() {
        let first = NSPasteboardItem(), second = NSPasteboardItem(), third = NSPasteboardItem()
        first.setString("ab", forType: .string)
        first.setData(Data([1, 2]), forType: .png)
        second.setData(Data([3, 4]), forType: .pdf)
        third.setString("c", forType: .string)
        var notices: [String] = []
        let capture = RichClipboard.read(items: [first, second, third], maximumTotalBytes: 5, fileMetadata: { _ in
            XCTFail("No files expected")
            return (nil, nil)
        }) { notices.append($0) }
        XCTAssertEqual(capture.items.compactMap(\.text), ["ab", "c"])
        XCTAssertEqual(capture.items.map(\.byteCount), [4, 1])
        XCTAssertEqual(capture.skippedCount, 1)
        XCTAssertEqual(notices, [L10n.tr("Пропущено элементов из-за общего лимита 100 МБ: {0}.", arguments: ["1"])])
    }

    func testFilesReadOffMainThreadAndOnlyWithinRemainingBudget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let files = try [4, 3, 2, 1].map { size -> NSURL in
            let url = root.appendingPathComponent("\(size).pdf")
            try Data(repeating: 1, count: size).write(to: url)
            return url as NSURL
        }
        XCTAssertTrue(board.writeObjects(files))
        var notices: [String] = []
        let result = await RichClipboard.readAsync(board, maximumTotalBytes: 6, fileMetadata: { url in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertNotEqual(url.lastPathComponent, "1.pdf", "No metadata once the budget is spent")
            return try RichClipboard.metadata(url)
        }, isCurrent: { _ in true }, skipped: { notices.append($0) })
        let capture = try XCTUnwrap(result)
        XCTAssertEqual(capture.items.compactMap(\.fileName), ["4.pdf", "2.pdf"])
        XCTAssertEqual(capture.skippedCount, 2)
        XCTAssertEqual(notices, [L10n.tr("Пропущено элементов из-за общего лимита 100 МБ: {0}.", arguments: ["2"])])
    }

    func testReplacementDuringFileReadRejectsEntireBatchEvenWithNoSourceFilter() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let text = NSPasteboardItem(), file = NSPasteboardItem()
        text.setString("old", forType: .string)
        file.setString("file:///tmp/fixture.pdf", forType: .fileURL)
        XCTAssertTrue(board.writeObjects([text, file]))
        let boardName = board.name.rawValue
        let result = await RichClipboard.readAsync(board, fileMetadata: { _ in
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                let board = NSPasteboard(name: .init(boardName))
                board.clearContents()
                board.setString("replacement", forType: .string)
                finished.signal()
            }
            XCTAssertEqual(finished.wait(timeout: .now() + 3), .success)
            return (nil, nil)
        }, isCurrent: { _ in true }, skipped: { _ in XCTFail("No diagnostics from a stale generation") })
        XCTAssertNil(result)
        let fresh = await RichClipboard.readAsync(board, isCurrent: { _ in true }, skipped: { _ in XCTFail() })
        XCTAssertEqual(fresh?.items.compactMap(\.text), ["replacement"])
    }

    func testDisabledOCRDeletionAndImmediateBackupRetainOnlyDeletionMarkers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let original = UserDefaults.standard.object(forKey: "search.ocr.enabled")
        defer {
            UserDefaults.standard.set(original, forKey: "search.ocr.enabled")
            try? FileManager.default.removeItem(at: root)
        }
        UserDefaults.standard.set(false, forKey: "search.ocr.enabled")
        let folder = root.appendingPathComponent("source")
        let source = AppModel(testDirectory: folder, pasteboard: isolatedPasteboard(), deviceID: "source")
        let target = AppModel(testDirectory: root.appendingPathComponent("target"), pasteboard: isolatedPasteboard(), deviceID: "target")
        let id = UUID(), kept = UUID(), purged = UUID(), stale = UUID()
        let content = ClipContent(kind: .image, text: "hidden payload", source: "Fixture", deviceName: "Mac",
                                  fingerprint: "hidden", representations: ["public.png": Data([1])])
        XCTAssertTrue(source.change(.insert(content), clip: id))
        XCTAssertTrue(source.change(.title("hidden title"), clip: id))
        XCTAssertTrue(target.change(.insert(content), clip: id))
        XCTAssertTrue(source.change(.insert(ClipContent(kind: .text, text: "keep", source: "Test", deviceName: "Mac",
                                                        fingerprint: "keep")), clip: kept))
        let store = try LocalSecretStore(directory: folder.appendingPathComponent("Local"))
        let entry = LocalTextIndex.Entry(fingerprint: "hidden", text: "recognized", formatVersion: 2)
        try store.set(JSONEncoder().encode([id: entry]), account: "ocr-index")
        source.textIndex.useStore(store)
        XCTAssertFalse(source.textIndex.enabled)
        XCTAssertNotNil(source.textIndex.entries[id])
        XCTAssertTrue(source.change(.delete, clip: id))
        XCTAssertNil(source.textIndex.entries[id])
        XCTAssertNil(LocalTextIndex(store: store).entries[id])
        XCTAssertTrue(source.change(.purge([stale]), clip: purged))
        XCTAssertTrue(source.change(.title("late title"), clip: purged))

        let archive = root.appendingPathComponent("copy.lentabackup")
        let password = "Test recovery password"
        try await source.exportArchive(to: archive, password: password)
        let header = try StreamingArchive.header(at: archive)
        let cipher = try PortableBackupFile.key(password: password, header: header)
        var operations: [HistoryOperation] = []
        let manifest = try StreamingArchive.read(from: archive, expectedHeader: header, cipher: cipher) { operations.append($0) }
        XCTAssertEqual(manifest.operationCount, 3)
        XCTAssertEqual(operations.filter { $0.clipID == id }.map(\.change), [.delete])
        XCTAssertEqual(operations.filter { $0.clipID == purged }.map(\.change), [.purge([stale])])
        try await target.restoreArchive(from: archive, password: password)
        XCTAssertEqual(target.replica.visible.map(\.id), [kept])
        XCTAssertTrue(target.replica.clips[id]?.deleted == true)
        XCTAssertTrue(target.replica.purgedOperationIDs.contains(stale))
        let reopened = AppModel(testDirectory: folder, pasteboard: isolatedPasteboard(), deviceID: "source")
        XCTAssertNil(reopened.textIndex.entries[id])
    }
}
