import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class Release37LayoutTests: XCTestCase {
    @MainActor func testSingleReturnKeepsReplacementFieldFocused() async throws {
        _ = NSApplication.shared
        var replica = Replica(device: "layout")
        let id = UUID()
        replica.make(.insert(CardText.content("one one", device: "QA")), clipID: id)
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(replica.clips[id])))
        defer { draft.invalidate() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let field = NSTextField(frame: NSRect(x: 12, y: 256, width: 300, height: 24))
        draft.scroll.frame = NSRect(x: 0, y: 0, width: 400, height: 230)
        window.contentView?.addSubview(draft.scroll)
        window.contentView?.addSubview(field)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        draft.find.show(replacing: true)
        draft.find.query = "one"
        draft.find.replacement = "two"
        field.stringValue = "two"
        XCTAssertTrue(window.makeFirstResponder(field))
        let responder = try XCTUnwrap(window.fieldEditor(false, for: field))
        for count in [2, 1] {
            let deadline = ContinuousClock.now + .seconds(3)
            while draft.find.matches.count != count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(draft.find.matches.count, count)
            draft.find.replace(all: false)
            XCTAssertTrue(window.firstResponder === responder)
        }
        XCTAssertEqual(draft.editor.string, "two two")
        draft.editor.undoManager?.undo()
        XCTAssertEqual(draft.editor.string, "two one")
    }

    @MainActor func testReplacementAtMinimumPreviewSize() async throws {
        _ = NSApplication.shared
        var replica = Replica(device: "layout")
        let id = UUID()
        let content = CardText.content("alpha beta\nalpha gamma", device: "QA")
        replica.make(.insert(content), clipID: id)
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(replica.clips[id])))
        defer { draft.invalidate() }
        let host = NSHostingView(rootView: ClipPreviewView(
            content: content, copy: {}, close: {}, fullscreen: {}, draft: draft, paste: {}
        ))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        draft.find.show()
        draft.find.query = "alpha"
        draft.find.replacement = "delta"
        let deadline = ContinuousClock.now + .seconds(3)
        while draft.find.matches.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(draft.find.matches.count, 2)
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            var heights = [CGFloat]()
            for replace in [false, true] {
                draft.find.show(replacing: replace)
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
                let scroll = try XCTUnwrap(draft.editor.enclosingScrollView)
                let rect = scroll.convert(scroll.bounds, to: host)
                XCTAssertEqual(host.bounds.width, 420, accuracy: 1)
                XCTAssertTrue(host.bounds.insetBy(dx: -1, dy: -1).contains(rect))
                XCTAssertGreaterThan(rect.height, 100)
                heights.append(rect.height)
                let name = (replace ? "replace" : "find") + (dark ? "-dark" : "-light")
                try captureSettingsPreview(host, name: name)
            }
            XCTAssertGreaterThan(heights[0] - heights[1], 15, "Replacement needs its own row")
        }
        XCTAssertEqual(draft.editor.string, content.text)
    }
}
