import AppKit
import XCTest
import LentaCore
@testable import Lenta

@MainActor final class DictationHistoryTests: XCTestCase {
    private func testSource() throws -> NSRunningApplication {
        // A command-line XCTest runner may have no Launch Services entry.
        // Only use process identity, never the active app, windows or AX.
        // The system Dock provides a stable bundle ID for exclusion tests.
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let app = NSRunningApplication(processIdentifier: ownPID),
           !app.isTerminated, app.bundleIdentifier?.isEmpty == false { return app }
        let dock = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            .first { $0.processIdentifier > 0 && !$0.isTerminated })
        let source = try XCTUnwrap(NSRunningApplication(processIdentifier: dock.processIdentifier))
        XCTAssertFalse(source.isTerminated)
        XCTAssertEqual(source.bundleIdentifier, "com.apple.dock")
        return source
    }

    private func isolatedModel(_ root: URL, _ board: NSPasteboard) throws -> AppModel {
        let suite = "org.lenta.dictation.history." + root.lastPathComponent
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return AppModel(testDirectory: root, pasteboard: board, deviceID: "dictation",
                        settingsDefaults: defaults, updateChannelEnabled: false)
    }

    func testDictationUsesTextHistoryWithoutChangingClipboard() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = try isolatedModel(root, board)
        model.paused = false
        model.excludedApps = ""
        board.clearContents()
        XCTAssertTrue(board.setString("original", forType: .string))
        let version = board.changeCount
        let target = try testSource()
        XCTAssertNil(model.fatalError)
        let text = "Первая строка\nВторая строка"
        let save = try XCTUnwrap(model.dictationWriter(for: target))
        for _ in 0..<2 { save(text) }
        XCTAssertTrue(model.hasPendingWrites)
        await model.waitForPendingEdits()
        XCTAssertNil(model.error)
        XCTAssertFalse(model.paused)
        XCTAssertFalse(model.temporaryStorage)
        XCTAssertEqual(model.replica.operations.count, 2)
        XCTAssertEqual(model.library.visible.count, 1)
        let card = try XCTUnwrap(model.library.visible.first?.content?.value)
        XCTAssertEqual(card.kind, .text)
        XCTAssertEqual(card.text, text)
        XCTAssertEqual(card.representations["public.utf8-plain-text"], Data(text.utf8))
        XCTAssertEqual(card.sourceBundleID, target.bundleIdentifier)
        if let name = target.localizedName { XCTAssertEqual(card.source, name) }
        XCTAssertEqual(board.changeCount, version)
        XCTAssertEqual(board.string(forType: .string), "original")
        model.keepDuplicates = true
        XCTAssertTrue(model.keepDuplicates)
        let next = try XCTUnwrap(model.dictationWriter(for: target))
        next(text)
        XCTAssertTrue(model.hasPendingWrites)
        await model.waitForPendingEdits()
        XCTAssertNil(model.error)
        XCTAssertFalse(model.paused)
        XCTAssertEqual(model.replica.operations.count, 3)
        XCTAssertEqual(model.library.visible.count, 2)
        await model.prepareForTermination()
        let reopened = try isolatedModel(root, board)
        XCTAssertNil(reopened.fatalError)
        XCTAssertEqual(reopened.library.visible.count, 2)
        XCTAssertTrue(reopened.library.visible.allSatisfy { $0.content?.value.text == text })
        await reopened.prepareForTermination()
    }

    func testHistoryPermissionCoversEntireDictation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = try isolatedModel(root, board)
        let app = try testSource()
        model.paused = true
        XCTAssertNil(model.dictationWriter(for: app))
        model.paused = false
        let paused = try XCTUnwrap(model.dictationWriter(for: app))
        model.paused = true
        model.paused = false
        paused("interrupted")
        let excluded = try XCTUnwrap(model.dictationWriter(for: app))
        model.excludedApps = try XCTUnwrap(app.bundleIdentifier)
        let privateStart = model.dictationWriter(for: app)
        model.excludedApps = ""
        excluded("changed")
        privateStart?("private")
        let filtered = try XCTUnwrap(model.dictationWriter(for: app))
        model.skipClipboardSecrets.toggle()
        filtered("old policy")
        let allowed = try XCTUnwrap(model.dictationWriter(for: app))
        allowed("current")
        await model.waitForPendingEdits()
        XCTAssertEqual(model.library.visible.compactMap { $0.content?.value.text }, ["current"])
        await model.prepareForTermination()
    }

    func testPauseAndExclusionsAlsoCancelQueuedDictations() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = try isolatedModel(root, board)
        let target = try testSource()
        model.paused = false
        model.excludedApps = ""
        model.recordDictation(" \n ", source: target)
        await model.waitForPendingEdits()
        model.recordDictation("queued", source: target)
        model.paused = true
        model.recordDictation("paused", source: target)
        model.paused = false
        await model.waitForPendingEdits()
        model.recordDictation("before exclusion", source: target)
        let sourceID = try XCTUnwrap(target.bundleIdentifier)
        model.excludedApps = "  " + sourceID.uppercased() + "  "
        model.recordDictation("excluded", source: target)
        await model.waitForPendingEdits()
        XCTAssertTrue(model.library.visible.isEmpty)
        model.excludedApps = ""
        model.recordDictation("allowed", source: target)
        await model.waitForPendingEdits()
        XCTAssertEqual(model.library.visible.compactMap { $0.content?.value.text }, ["allowed"])
        await model.prepareForTermination()
    }

    func testDictationHistoryHonorsSecretFilterAndKeepsShortCodes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = try isolatedModel(root, board)
        let target = try testSource()
        model.paused = false
        model.excludedApps = ""
        model.skipClipboardSecrets = true
        let synthetic = "Bearer " + String(repeating: "Z", count: 32)
        model.recordDictation(synthetic, source: target)
        model.recordDictation("123456", source: target)
        await model.waitForPendingEdits()
        XCTAssertEqual(model.library.visible.compactMap { $0.content?.value.text }, ["123456"])
        model.skipClipboardSecrets = false
        model.recordDictation(synthetic, source: target)
        model.skipClipboardSecrets = true
        model.skipClipboardSecrets = false
        await model.waitForPendingEdits()
        XCTAssertEqual(model.library.visible.compactMap { $0.content?.value.text }, ["123456"])
        model.recordDictation(synthetic, source: target)
        await model.waitForPendingEdits()
        XCTAssertTrue(model.library.visible.contains { $0.content?.value.text == synthetic })
        await model.prepareForTermination()
    }
}
