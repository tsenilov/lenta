import XCTest
import AppKit
@testable import Lenta

private final class CountingScrollView: NSScrollView {
    private(set) var styleAssignments = 0

    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set {
            styleAssignments += 1
            super.scrollerStyle = newValue
        }
    }
}

final class ShelfScrollTests: XCTestCase {
    @MainActor func testAlwaysVisibleScrollbarsStaySmallAndTransparent() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 300, height: 120)
        let scroll = NSScrollView(frame: frame)
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true

        ScrollbarStyleAnchor.applyStyle(to: scroll, alwaysVisible: true)
        XCTAssertEqual(scroll.scrollerStyle, .legacy)
        XCTAssertFalse(scroll.autohidesScrollers)
        XCTAssertFalse(scroll.drawsBackground)
        XCTAssertFalse(scroll.contentView.drawsBackground)
        XCTAssertEqual(try XCTUnwrap(scroll.verticalScroller).controlSize, .small)
        XCTAssertEqual(try XCTUnwrap(scroll.horizontalScroller).controlSize, .small)

        ScrollbarStyleAnchor.applyStyle(to: scroll, alwaysVisible: false)
        XCTAssertEqual(scroll.scrollerStyle, .overlay)
        XCTAssertTrue(scroll.autohidesScrollers)
    }

    @MainActor func testDeferredStyleUpdatesUseTheLatestIdentifierOnce() async throws {
        _ = NSApplication.shared
        let scroll = CountingScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 1800, height: 100))
        let anchor = ScrollbarStyleAnchor()
        scroll.documentView = document
        document.addSubview(anchor)
        XCTAssertTrue(anchor.enclosingScrollView === scroll)
        await flushStyleUpdates()

        let before = scroll.styleAssignments
        for index in 1...64 {
            anchor.scrollIdentifier = "fixture.shelf.\(index)"
            anchor.applyStyle()
        }
        await flushStyleUpdates()

        XCTAssertEqual(scroll.styleAssignments - before, 1)
        XCTAssertEqual(scroll.identifier?.rawValue, "fixture.shelf.64")
    }

    @MainActor func testDetachedStyleUpdateAllowsLaterAttachment() async {
        _ = NSApplication.shared
        let anchor = ScrollbarStyleAnchor()
        anchor.applyStyle()
        await flushStyleUpdates()

        let previousScroll = CountingScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        let previousDocument = NSView(frame: NSRect(x: 0, y: 0, width: 1800, height: 100))
        previousScroll.documentView = previousDocument
        let scroll = CountingScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 1800, height: 100))
        scroll.documentView = document
        let previousAssignments = previousScroll.styleAssignments
        let before = scroll.styleAssignments
        anchor.scrollIdentifier = "fixture.attached"
        previousDocument.addSubview(anchor)
        anchor.removeFromSuperview()
        document.addSubview(anchor)
        await flushStyleUpdates()

        XCTAssertEqual(previousScroll.styleAssignments, previousAssignments)
        XCTAssertEqual(scroll.styleAssignments - before, 1)
        XCTAssertEqual(scroll.identifier?.rawValue, "fixture.attached")
    }

    @MainActor func testScrollerPreferenceChangeReappliesStyleOnAttachedViewport() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("Requires an AppKit display") }
        let frame = NSRect(x: 0, y: 0, width: 300, height: 120)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let scroll = CountingScrollView(frame: frame)
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 1800, height: 100))
        let anchor = ScrollbarStyleAnchor()
        scroll.documentView = document
        document.addSubview(anchor)
        window.contentView = scroll
        await flushStyleUpdates()
        let expected = scroll.scrollerStyle
        scroll.scrollerStyle = expected == .overlay ? .legacy : .overlay
        let before = scroll.styleAssignments
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        await flushStyleUpdates()
        XCTAssertEqual(scroll.styleAssignments, before + 1)
        XCTAssertEqual(scroll.scrollerStyle, expected)
        XCTAssertFalse(scroll.drawsBackground)
        XCTAssertFalse(scroll.contentView.drawsBackground)
    }

    @MainActor private func flushStyleUpdates() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor func testWheelMovesShelfHorizontallyAndLeavesHorizontalOrZoomEventsAlone() throws {
        _ = NSApplication.shared
        let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:300,height:120))
        scroll.documentView = NSView(frame:NSRect(x:0,y:0,width:1800,height:100))
        scroll.hasHorizontalScroller = true; scroll.tile()
        func wheel(_ x:Int32,_ y:Int32) throws -> NSEvent {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:2,wheel1:y,wheel2:x,wheel3:0))
            return try XCTUnwrap(NSEvent(cgEvent:cg))
        }
        XCTAssertTrue(ScrollbarStyleAnchor.scrollWheelHorizontally(try wheel(0,-3),in:scroll))
        XCTAssertGreaterThan(scroll.contentView.bounds.origin.x,0)
        let after = scroll.contentView.bounds.origin.x
        XCTAssertFalse(ScrollbarStyleAnchor.scrollWheelHorizontally(try wheel(2,0),in:scroll))
        XCTAssertEqual(scroll.contentView.bounds.origin.x,after)
        let zoom = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:-3,wheel2:0,wheel3:0))
        zoom.flags = .maskControl
        XCTAssertFalse(ScrollbarStyleAnchor.scrollWheelHorizontally(try XCTUnwrap(NSEvent(cgEvent:zoom)),in:scroll))
        XCTAssertEqual(scroll.contentView.bounds.origin.x,after)
    }
    @MainActor func testPreciseTrackpadInputIsNotRemappedButOwnSmoothWheelIs() throws {
        _ = NSApplication.shared
        let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:300,height:120))
        scroll.documentView = NSView(frame:NSRect(x:0,y:0,width:1800,height:100)); scroll.tile()
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:-25,wheel2:0,wheel3:0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous,value:1)
        XCTAssertFalse(ScrollbarStyleAnchor.scrollWheelHorizontally(try XCTUnwrap(NSEvent(cgEvent:cg)),in:scroll))
        cg.setIntegerValueField(.eventSourceUserData,value:MouseScrollController.marker)
        XCTAssertTrue(ScrollbarStyleAnchor.scrollWheelHorizontally(try XCTUnwrap(NSEvent(cgEvent:cg)),in:scroll))
        XCTAssertGreaterThan(scroll.contentView.bounds.origin.x,0)
    }

    @MainActor func testLocalReverseChangesOnlyDiscreteWheelAndPreservesOriginal() throws {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        let event = try XCTUnwrap(NSEvent(cgEvent: cg))
        let reversed = try XCTUnwrap(ScrollbarStyleAnchor.reversedWheel(event))
        XCTAssertEqual(reversed.scrollingDeltaY, -event.scrollingDeltaY)
        XCTAssertEqual(event.cgEvent?.getIntegerValueField(.scrollWheelEventDeltaAxis1), 3)
        cg.flags = .maskAlternate
        XCTAssertNil(ScrollbarStyleAnchor.reversedWheel(try XCTUnwrap(NSEvent(cgEvent: cg))))
        cg.flags = []
        cg.setIntegerValueField(.eventSourceUserData, value: MouseScrollController.marker)
        XCTAssertNil(ScrollbarStyleAnchor.reversedWheel(try XCTUnwrap(NSEvent(cgEvent: cg))))
        cg.setIntegerValueField(.eventSourceUserData, value: 0)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        XCTAssertNil(ScrollbarStyleAnchor.reversedWheel(try XCTUnwrap(NSEvent(cgEvent: cg))))
    }
}
