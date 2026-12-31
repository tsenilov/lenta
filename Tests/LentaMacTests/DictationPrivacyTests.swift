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

    func testRecipientIdentityRejectsReusedPIDAndTerminationWithNoForeground() async {
        typealias State = DictationController.RecipientState
        func state(_ foreground: pid_t?, source: pid_t = 42, terminated: Bool = false,
                   sameProcess: Bool = true) -> State {
            State.evaluate(originalPID: 42, sourcePID: source, terminated: terminated,
                           foregroundPID: foreground, sameProcess: sameProcess)
        }
        XCTAssertEqual(state(42), .active)
        XCTAssertEqual(state(42, sameProcess: false), .departed)
        XCTAssertEqual(state(43, source: 43), .departed)
        XCTAssertEqual(state(nil, terminated: true), .departed)
        XCTAssertEqual(state(42, terminated: true), .departed)
        for pid in [nil, 0, -1] as [pid_t?] {
            XCTAssertEqual(state(pid, sameProcess: false), .unknown)
        }
    }

    func testAppSwitchClosesAudioAndSavesOnceEvenAfterImmediateReturn() async throws {
        _ = NSApplication.shared
        let suite = "org.lenta.dictation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DictationController(defaults: defaults)
        defer { controller.shutdown() }
        let source = try XCTUnwrap(NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.dock").first)
        let saved = expectation(description: "Final decoder received end of audio")
        var phrases: [String] = []
        controller.makeHistoryWriter = { app in
            XCTAssertEqual(app.processIdentifier, source.processIdentifier)
            return { phrases.append($0); saved.fulfill() }
        }
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.beginHistory(source, secure: false)
        // Never start the engine or access a real microphone. The decoder
        // cannot finish until stop() closes the recorder's stream.
        let audio = DictationRecorder()
        let recognition = Task<String, Error> {
            for await _ in audio.available {}
            try Task.checkCancellation()
            return "before switching"
        }
        let other = NSRunningApplication.current
        controller.applicationChanged(other) // permission prompt, before recording
        controller.monitorRecording(audio, source: source, pid: source.processIdentifier, recognition: recognition)
        controller.applicationChanged(nil)
        controller.applicationChanged(other, terminated: true)
        controller.applicationChanged(source)
        XCTAssertTrue(controller.status.isEmpty)
        controller.applicationChanged(other)
        XCTAssertFalse(controller.status.isEmpty)
        controller.applicationChanged(source)
        controller.applicationChanged(other)
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(phrases, ["before switching"])
        XCTAssertFalse(controller.status.isEmpty)
        XCTAssertFalse(controller.status.contains("before switching"))
        XCTAssertTrue(NSApp.windows.allSatisfy { windows.contains(ObjectIdentifier($0)) })
        controller.stopForPrivacy()
        XCTAssertTrue(controller.status.isEmpty)
    }

    func testSourceTerminationFinishesRecordingAndPrivacyStopCancelsPendingRecognition() async throws {
        let suite = "org.lenta.dictation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DictationController(defaults: defaults)
        defer { controller.shutdown() }
        let source = try XCTUnwrap(NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.dock").first)
        controller.makeHistoryWriter = { _ in { _ in XCTFail("Saved after privacy stop") } }
        controller.beginHistory(source, secure: false)
        let recognition = Task<String, Error> { "private" }
        controller.monitorRecording(DictationRecorder(), source: source, pid: source.processIdentifier,
                                    recognition: recognition)
        controller.applicationChanged(nil)
        XCTAssertTrue(controller.status.isEmpty)
        controller.applicationChanged(source, terminated: true)
        XCTAssertFalse(controller.status.isEmpty)
        // Lock arrives on the same actor before the final decoder can return.
        controller.stopForPrivacy()
        XCTAssertTrue(recognition.isCancelled)
        _ = try? await recognition.value
        XCTAssertTrue(controller.status.isEmpty)
        XCTAssertFalse(controller.busy)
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
        controller.complete("First\nSecond", insertionConfirmed: false)
        XCTAssertFalse(controller.status.isEmpty)
        XCTAssertFalse(controller.status.contains("First"))
        controller.complete("duplicate", insertionConfirmed: true)
        XCTAssertTrue(controller.status.isEmpty)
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
