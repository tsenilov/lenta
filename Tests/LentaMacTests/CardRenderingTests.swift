import AppKit
import Combine
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class CardRenderingTests: XCTestCase {
    @MainActor func testDateClockDefersRefreshAndCancelsHiddenTick() async throws {
        let clock = CardDateClock()
        let previous = clock.now
        clock.setRunning(true)
        XCTAssertEqual(clock.now, previous)
        clock.setRunning(false)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(clock.now, previous)
        clock.setRunning(true)
        defer { clock.setRunning(false) }
        for _ in 0..<40 where clock.now == previous { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertGreaterThan(clock.now, previous)
    }

    @MainActor func testRelativeDatesPauseWhileThePanelIsHidden() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("Requires a screen") }
        let panel = ClipboardPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { panel.orderOut(nil) }
        XCTAssertFalse(panel.panelState.isVisible)
        XCTAssertFalse(panel.panelState.dates.running)
        var states: [Bool] = []
        let token = panel.panelState.$isVisible.sink { states.append($0) }
        defer { token.cancel() }
        panel.orderFront(nil)
        XCTAssertTrue(panel.panelState.isVisible)
        XCTAssertTrue(panel.panelState.dates.running)
        panel.orderFront(nil)
        panel.orderOut(nil)
        XCTAssertFalse(panel.panelState.isVisible)
        XCTAssertFalse(panel.panelState.dates.running)
        panel.makeKeyAndOrderFront(nil)
        XCTAssertTrue(panel.panelState.isVisible)
        XCTAssertTrue(panel.panelState.dates.running)
        panel.hideForPrivacy()
        panel.hideForPrivacy()
        XCTAssertEqual(states, [false, true, false, true, false])
    }

    @MainActor func testCardEqualityTracksVisualChangesIncludingSameID() throws {
        var replica = Replica(device: "test")
        let id = UUID()
        let actions = CardButtonActions()
        let content = ClipContent(kind: .text, text: "One", source: "Test", deviceName: "Mac", fingerprint: "one")
        replica.make(.insert(content), clipID: id)
        let clip = try XCTUnwrap(replica.clips[id])
        let first = ClipCard(clip: clip, index: 0, selected: false, actions: actions)
        XCTAssertEqual(first, ClipCard(clip: clip, index: 0, selected: false, actions: actions))
        XCTAssertNotEqual(first, ClipCard(clip: clip, index: 0, selected: true, actions: actions))
        XCTAssertNotEqual(first, ClipCard(clip: clip, index: 1, selected: false, actions: actions))
        XCTAssertNotEqual(first, ClipCard(clip: clip, index: 0, selected: false, actions: CardButtonActions()))
        var other = first
        other.panelState = ClipboardPanelState()
        XCTAssertNotEqual(first, other)
        var samePanel = other
        XCTAssertEqual(samePanel, other)
        samePanel.panelState = ClipboardPanelState()
        XCTAssertNotEqual(samePanel, other)
        other = first
        other.pinned = true
        XCTAssertNotEqual(first, other)
        other = first
        other.nextInQueue = true
        XCTAssertNotEqual(first, other)
        other = first
        other.searchQuery = "One"
        XCTAssertNotEqual(first, other)
        var recognized = other
        recognized.recognized = .init(fingerprint: "one", text: "One", formatVersion: 2)
        XCTAssertNotEqual(other, recognized)
        other = recognized
        other.recognized = .init(fingerprint: "one", text: "Two", formatVersion: 2)
        XCTAssertNotEqual(other, recognized)
        var edited = content
        edited.text = "Two"
        edited.fingerprint = "two"
        var previous = first
        for change in [Change.title("Title"), .favorite(true), .collection("Group"), .touch(.now), .insert(edited)] {
            replica.make(change, clipID: id)
            let current = ClipCard(clip: try XCTUnwrap(replica.clips[id]), index: 0, selected: false, actions: actions)
            XCTAssertNotEqual(previous, current)
            previous = current
        }
    }
}

extension CardRenderingTests {
    @MainActor private final class Probe {
        weak var current: CardButtonActions?
        var calls: [String] = []
        func capture(_ actions: CardButtonActions) -> Text {
            current = actions
            return Text("Same card")
        }
    }

    @MainActor func testNativeCardRefreshesBothActionsWithoutChangingDisplayedContent() throws {
        let probe = Probe(), id = UUID()
        @MainActor func target(_ version: Int) -> some View {
            CardReorderTarget(enabled: true, target: id, receive: { _ in false },
                              preview: { probe.calls.append("preview \(version)") },
                              favorite: { probe.calls.append("favorite \(version)") }) { actions in
                probe.capture(actions)
            }
        }
        let host = NSHostingView(rootView: target(1))
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 218, height: 230),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let actions = try XCTUnwrap(probe.current)
        actions.preview()
        actions.favorite()
        host.rootView = target(2)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(actions === probe.current)
        actions.preview()
        actions.favorite()
        XCTAssertEqual(probe.calls, ["preview 1", "favorite 1", "preview 2", "favorite 2"])
    }
}
