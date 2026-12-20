import AppKit
import XCTest
@testable import Lenta

final class ShortcutRecorderTests: XCTestCase {
    @MainActor func testPreviousWindowCleanupLeavesCurrentShortcutRecorderInControl() async {
        _ = NSApplication.shared
        let (previousWindow, previous) = makeRecorder()
        let (currentWindow, current) = makeRecorder()
        defer {
            _ = previous.resignFirstResponder()
            _ = current.resignFirstResponder()
            ShortcutCapture.receive = nil
            previousWindow.orderOut(nil)
            currentWindow.orderOut(nil)
        }

        XCTAssertTrue(previous.sendAction(previous.action, to: previous.target))
        XCTAssertTrue(previous.recording)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: previousWindow)
        XCTAssertTrue(current.sendAction(current.action, to: current.target))
        XCTAssertTrue(current.recording)
        XCTAssertNotNil(ShortcutCapture.receive)

        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while previous.recording && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertFalse(previous.recording, "The old window's deferred cleanup must actually run")
        XCTAssertTrue(current.recording)
        XCTAssertNotNil(ShortcutCapture.receive, "The old window must not remove the current capture")

        _ = current.resignFirstResponder()
        XCTAssertFalse(current.recording)
        XCTAssertNil(ShortcutCapture.receive)
        var invoked = false
        ShortcutCapture.dispatch(ShortcutAction.open.initial) { invoked = true }
        XCTAssertTrue(invoked, "Normal shortcut dispatch resumes after the current recorder stops")
    }

    @MainActor private func makeRecorder() -> (NSWindow, RecorderButton) {
        let frame = NSRect(x: 0, y: 0, width: 220, height: 120)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let recorder = RecorderButton()
        recorder.frame = NSRect(x: 10, y: 10, width: 120, height: 25)
        window.contentView?.addSubview(recorder)
        return (window, recorder)
    }
}
