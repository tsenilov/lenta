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

    func testTranscriptEditsStayHiddenUntilExplicitActionAndAreReleasedOnDisable() async throws {
        _ = NSApplication.shared
        let suite = "org.lenta.dictation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "dictation.enabled")
        let controller = DictationController(defaults: defaults)
        defer { controller.shutdown() }
        let window = controller.makeTranscript("synthetic")
        let scroll = try XCTUnwrap(window.contentView as? NSScrollView)
        let editor = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertFalse(window.isRestorable)
        XCTAssertEqual(window.sharingType, .none)
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
        let copy = try XCTUnwrap(window.titlebarAccessoryViewControllers.first?.view as? NSButton)
        XCTAssertNotNil(copy.action)
        XCTAssertTrue(copy.target === controller)
        XCTAssertTrue(editor.isEditable)
        XCTAssertFalse(editor.isRichText)
        XCTAssertTrue(editor.allowsUndo)
        XCTAssertFalse((editor.accessibilityLabel() ?? "").isEmpty)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 9, length: 0))
        editor.string = ""
        editor.didChangeText()
        XCTAssertFalse(copy.isEnabled)
        editor.string = "manual edit"
        editor.didChangeText()
        XCTAssertTrue(copy.isEnabled)
        controller.stopForPrivacy()
        controller.resumeLocalPreparation(session: unlocked)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(scroll.documentView === editor)
        XCTAssertEqual(editor.string, "manual edit")
        controller.setEnabled(false)
        XCTAssertNil(scroll.documentView)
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
