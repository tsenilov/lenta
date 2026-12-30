import AppKit
import XCTest
@testable import Lenta

@MainActor final class DictationPrivacyTests: XCTestCase {
    private var unlocked: [String: Any] {
        [kCGSessionOnConsoleKey as String: true, kCGSessionLoginDoneKey as String: true]
    }

    func testOnlyInterruptedLocalStartupResumesAfterUnlock() async throws {
        let suite = "org.lenta.dictation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "dictation.enabled")
        // Stay on the main actor until all scheduled preparations are cancelled.
        let controller = DictationController(defaults: defaults)
        defer { controller.shutdown() }
        XCTAssertTrue(controller.busy)
        controller.stopForPrivacy()
        controller.stopForPrivacy()
        var locked = unlocked
        locked["CGSSessionScreenIsLocked"] = true
        controller.resumeLocalPreparation(session: locked)
        XCTAssertFalse(controller.busy)
        controller.resumeLocalPreparation(session: unlocked)
        XCTAssertTrue(controller.busy)
        controller.stopForPrivacy()
        controller.setEnabled(false)
        controller.resumeLocalPreparation(session: unlocked)
        XCTAssertFalse(controller.busy)
        controller.setEnabled(true)
        controller.stopForPrivacy()
        controller.resumeLocalPreparation(session: unlocked)
        XCTAssertFalse(controller.busy, "Never restart a user-initiated download")
    }

    func testWakeRetriesOnlyTheInterruptedLocalStartup() throws {
        let suite = "org.lenta.dictation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "dictation.enabled")
        let controller = DictationController(defaults: defaults)
        defer { controller.shutdown() }
        controller.stopForPrivacy()
        controller.restoreKey(session: nil)
        controller.restoreKey(session: nil, attempt: 1)
        XCTAssertFalse(controller.busy)
        controller.restoreKey(session: nil, attempt: 2)
        XCTAssertEqual(controller.keyState, .waitingForSession)
        XCTAssertTrue(controller.keyState.canRetry)
        controller.restoreKey(session: unlocked)
        XCTAssertTrue(controller.busy)
        XCTAssertFalse(controller.keyState.canRetry)
        controller.setEnabled(false)
        controller.restoreKey(session: unlocked)
        XCTAssertFalse(controller.busy)
        XCTAssertEqual(controller.keyState, .inactive)
    }

    func testInterruptedRecordingOnlyLeavesANeutralSettingsStatus() throws {
        _ = NSApplication.shared
        let suite = "org.lenta.dictation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DictationController(defaults: defaults)
        defer { controller.shutdown() }
        let source = try XCTUnwrap(NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.dock").first)
        var saved: [String] = []
        controller.makeHistoryWriter = { _ in { saved.append($0) } }
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.beginHistory(source, secure: false)
        controller.completeInterrupted("test-partial")
        XCTAssertFalse(controller.status.isEmpty)
        XCTAssertFalse(controller.status.contains("test-partial"))
        XCTAssertEqual(saved, ["test-partial"])
        let notice = controller.status
        controller.stopForPrivacy()
        XCTAssertTrue(controller.status.isEmpty)
        controller.beginHistory(source, secure: false)
        controller.completeInterrupted("")
        XCTAssertFalse(controller.status.isEmpty)
        XCTAssertNotEqual(notice, controller.status)
        let emptyResult = controller.status
        controller.completeInterrupted("not confirmed", failed: false)
        XCTAssertEqual(controller.status, emptyResult)
        XCTAssertEqual(saved, ["test-partial"])
        XCTAssertTrue(NSApp.windows.allSatisfy { windows.contains(ObjectIdentifier($0)) })
    }

    func testUnconfirmedInsertionSavesOnceWithoutPresentingOrReopeningText() throws {
        _ = NSApplication.shared
        let suite = "org.lenta.dictation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DictationController(defaults: defaults)
        defer { controller.shutdown() }
        let source = try XCTUnwrap(NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.dock").first)
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        var saved: [String] = []
        controller.makeHistoryWriter = { app in
            XCTAssertEqual(app.processIdentifier, source.processIdentifier)
            return { saved.append($0) }
        }
        controller.beginHistory(source, secure: false)
        controller.complete("First\nSecond")
        controller.complete("duplicate")
        controller.resumeLocalPreparation(session: unlocked)
        XCTAssertEqual(saved, ["First\nSecond"])
        XCTAssertTrue(NSApp.windows.allSatisfy { windows.contains(ObjectIdentifier($0)) })
        controller.beginHistory(source, secure: true)
        controller.complete("protected")
        controller.beginHistory(source, secure: false)
        controller.stopForPrivacy()
        controller.complete("cancelled")
        XCTAssertEqual(saved.count, 1)
    }

    func testCancellationStopsBeforeNextAudioChunk() async {
        let count = await Task {
            var sent = 0
            do {
                try DictationEngine.forEachChunk(count: 16_000 * 60) { _, _ in
                    sent += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                XCTFail("Expected cancellation")
            } catch is CancellationError {
                return sent
            } catch {
                XCTFail(String(describing: error))
            }
            return -1
        }.value
        XCTAssertEqual(count, 1)
    }
}
