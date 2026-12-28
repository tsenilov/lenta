import AppKit
import XCTest
import LentaCore
@testable import Lenta

@MainActor final class DictationHistoryTests: XCTestCase {
    func testDictationUsesTextHistoryWithoutChangingClipboard() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "dictation")
        model.paused = false
        model.excludedApps = ""
        board.clearContents()
        XCTAssertTrue(board.setString("original", forType: .string))
        let version = board.changeCount
        let target = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
        XCTAssertNotNil(NSRunningApplication(processIdentifier: target.processIdentifier))
        XCTAssertFalse(target.isTerminated)
        XCTAssertNil(model.fatalError)
        let text = "Первая строка\nВторая строка"
        for _ in 0..<2 { model.recordDictation(text, pid: target.processIdentifier) }
        await model.waitForPendingEdits()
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
        model.recordDictation(text, pid: target.processIdentifier)
        await model.waitForPendingEdits()
        XCTAssertEqual(model.library.visible.count, 2)
        await model.prepareForTermination()
        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "dictation")
        XCTAssertNil(reopened.fatalError)
        XCTAssertEqual(reopened.library.visible.count, 2)
        XCTAssertTrue(reopened.library.visible.allSatisfy { $0.content?.value.text == text })
        await reopened.prepareForTermination()
    }

    func testPauseAndExclusionsAlsoCancelQueuedDictations() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "dictation")
        let target = try XCTUnwrap(NSWorkspace.shared.frontmostApplication)
        let pid = target.processIdentifier
        model.paused = false
        model.excludedApps = ""
        model.recordDictation(" \n ", pid: pid)
        await model.waitForPendingEdits()
        model.recordDictation("queued", pid: pid)
        model.paused = true
        model.recordDictation("paused", pid: pid)
        model.paused = false
        await model.waitForPendingEdits()
        model.recordDictation("before exclusion", pid: pid)
        model.excludedApps = "  " + (target.bundleIdentifier ?? "unknown").uppercased() + "  "
        model.recordDictation("excluded", pid: pid)
        await model.waitForPendingEdits()
        XCTAssertTrue(model.library.visible.isEmpty)
        await model.prepareForTermination()
    }

    func testDictationHistoryHonorsSecretFilterAndKeepsShortCodes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "dictation")
        let pid = try XCTUnwrap(NSWorkspace.shared.frontmostApplication).processIdentifier
        model.paused = false
        model.excludedApps = ""
        model.skipClipboardSecrets = true
        let synthetic = "Bearer " + String(repeating: "Z", count: 32)
        model.recordDictation(synthetic, pid: pid)
        model.recordDictation("123456", pid: pid)
        await model.waitForPendingEdits()
        XCTAssertEqual(model.library.visible.compactMap { $0.content?.value.text }, ["123456"])
        model.skipClipboardSecrets = false
        model.recordDictation(synthetic, pid: pid)
        await model.waitForPendingEdits()
        XCTAssertTrue(model.library.visible.contains { $0.content?.value.text == synthetic })
        await model.prepareForTermination()
    }
}
