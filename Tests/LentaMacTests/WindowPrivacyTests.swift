import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class WindowPrivacyTests: XCTestCase {
    @MainActor func testLateNearbyPreviewCannotReopenAfterPrivacyDismissal() {
        let state = ClipboardPanelState()
        state.setVisible(true)
        let request = ClipboardPanelState.PreviewRequest(id: UUID(), generation: state.privacyGeneration)
        XCTAssertTrue(request.canPresent(in: state))
        state.setVisible(false)
        XCTAssertFalse(request.canPresent(in: state))
        state.invalidateReturns()
        state.setVisible(true)
        XCTAssertFalse(request.canPresent(in: state))
        let fresh = ClipboardPanelState.PreviewRequest(id: UUID(), generation: state.privacyGeneration)
        XCTAssertTrue(fresh.canPresent(in: state))
    }

    @MainActor func testPrivacyHideInvalidatesDragEvenWhenPanelWasAlreadyConcealed() {
        _ = NSApplication.shared
        let panel = ClipboardPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let search = QuickSearchPanel(), preview = QuickPreviewController()
        let source = DragPanelSource(panel)
        var drag = DragPanelVisibility(controlHeld: true)
        XCTAssertTrue(drag.shouldHide(pointerY: 110, panelTop: 100))
        panel.orderOut(nil)
        XCTAssertTrue(source.current === panel, "An ordinary cancellation can still restore the panel")
        AppDelegate.hideClipboardWindows(panel: panel, search: search, preview: preview)
        XCTAssertTrue(drag.shouldRestore(after: []))
        XCTAssertNil(source.current, "Late drag completion must not bring private content back")
        let next = DragPanelSource(panel)
        XCTAssertTrue(next.current === panel)
        AppDelegate.hideClipboardWindows(panel: panel, search: search, preview: preview)
        XCTAssertNil(next.current)
        XCTAssertNil(source.current)
    }

    @MainActor func testPrivacyHideCancelsAutomaticReturnWithoutClosing() {
        let preview = QuickPreviewController()
        var returned = false
        preview.registerCloseHandler { returned = true }
        preview.hideForPrivacy()
        preview.hideForPrivacy()
        preview.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertFalse(returned)
        XCTAssertFalse(preview.resumeEditedDraft())
    }

    @MainActor func testPrivacyHidePreservesEditorUntilManualReturn() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("Requires a screen") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "privacy")
        var replica = Replica(device: "privacy")
        let id = UUID()
        replica.make(.insert(CardText.content("Original", device: "privacy")), clipID: id)
        let preview = QuickPreviewController()
        var returns = 0
        preview.show(try XCTUnwrap(replica.clips[id]), model: model,
                     paste: { _, _ in XCTFail("Hiding should never paste") }, onClose: { returns += 1 })
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === preview })
        defer { window.close() }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("Draft", replacementRange: NSRange(location: 0, length: 8))
        let panel = ClipboardPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let search = QuickSearchPanel()
        let target = UUID()
        search.suspendForPreview(target: target)
        for _ in 0..<2 {
            AppDelegate.hideClipboardWindows(panel: panel, search: search, preview: preview)
        }
        XCTAssertTrue(search.awaitingPreview)
        XCTAssertFalse(search.isVisible)
        await Task.yield()
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(preview.hasHiddenEdits)
        XCTAssertEqual(returns, 0)
        XCTAssertTrue(preview.resumeEditedDraft())
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(preview.hasHiddenEdits)
        XCTAssertEqual(editor.string, "Draft")
        window.close()
        XCTAssertEqual(returns, 0)
        XCTAssertFalse(search.awaitingPreview)
        XCTAssertFalse(preview.resumeEditedDraft())

        preview.show(try XCTUnwrap(replica.clips[id]), model: model,
                     paste: { _, _ in XCTFail("No paste expected") }, onClose: { returns += 1 })
        panel.orderFront(nil)
        search.show(on: try XCTUnwrap(NSScreen.main), model: model, paste: { _ in XCTFail("No paste expected") })
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(search.isVisible)
        AppDelegate.hideClipboardWindows(panel: panel, search: search, preview: preview)
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(search.isVisible)
        XCTAssertNil(search.contentView)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(window.contentView)
        XCTAssertEqual(returns, 0)
    }
}
