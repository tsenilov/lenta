import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class QuickSearchViewTests: XCTestCase {
    @MainActor func testSourceOnlyHitsKeepDistinctSafeCardLabels() throws {
        var replica = Replica(device: "mac")
        func result(_ text: String, title: String? = nil) throws -> SearchMatch {
            let id = UUID()
            let content = ClipContent(kind: .text, text: text, source: "Safari", deviceName: "Mac",
                                      fingerprint: id.uuidString)
            replica.make(.insert(content), clipID: id)
            if let title { replica.make(.title(title), clipID: id) }
            let clip = try XCTUnwrap(replica.clips[id])
            return try XCTUnwrap(SearchMatch.find(clip, query: "safari"))
        }
        XCTAssertEqual(try result("First\ncard").cardSummary, "First card")
        XCTAssertEqual(try result("Second card").cardSummary, "Second card")
        XCTAssertEqual(try result("Body", title: "My title").cardSummary, "My title")
        XCTAssertNil(try result("Safari in the body").cardSummary)
        let link = "https://user:SECRET" + String(repeating: "a", count: 1000) + "@example.org/page?key=PRIVATE#fragment"
        XCTAssertEqual(try result(link).cardSummary, "example.org/page…")
        let source = SearchExcerpt.sourceLabel("Safari", query: "far", contrast: .increased)
        XCTAssertEqual(String(source.characters), "Safari")
        XCTAssertEqual(source.runs.count, 3)
    }

    @MainActor func testHintsOnlyOfferActionsForCurrentSelection() {
        let text = ClipContent(kind: .text, text: "hello", source: "Notes", deviceName: "Mac", fingerprint: "t")
        let photo = ClipContent(kind: .image, text: "photo", source: "Photos", deviceName: "Mac", fingerprint: "i")
        let key = "⇧↵"
        XCTAssertTrue(QuickSearchView.commandHint(for: nil, preview: true, plainKey: key).isEmpty)
        XCTAssertTrue(QuickSearchView.commandHint(for: text, preview: false, plainKey: key).contains(key))
        let hint = QuickSearchView.commandHint(for: photo, preview: true, plainKey: key)
        XCTAssertFalse(hint.contains(key))
        XCTAssertTrue(hint.contains("⌘Y"))
        XCTAssertTrue(hint.contains("↵"))
        XCTAssertFalse(QuickSearchView.commandHint(for: photo, preview: false, plainKey: key).contains("⌘Y"))
        XCTAssertFalse(QuickSearchView.commandHint(for: text, preview: true, plainKey: nil).contains(key))
    }

    @MainActor func testRefinementInSmartScopePreviewAndBothPasteActions() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        var saved = SmartCollection(name: "Билеты", query: "", filter: .init())
        saved.conditions.sources = ["Trips"]
        try model.saveRule(saved)
        let target = UUID()
        let text = String(repeating: "Маршрут · ", count: 420) + " Поезд в Берлин, отправление в 09:30"
        for (id, app, body) in [(target, "Trips", text), (UUID(), "Notes", "Берлин"), (UUID(), "Notes", ",thkby")] {
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: body, source: app, deviceName: "Mac",
                fingerprint: id.uuidString)), clip: id))
        }
        let state = QuickSelection()
        state.scope = .smart(saved.id)
        state.query = ",thkby"
        var pasted = [UUID](), plain = [UUID](), preview = [UUID]()
        model.previewRequested = { preview.append($0.id) }
        let host = NSHostingView(rootView: QuickSearchView(model: model, index: model.textIndex, selection: state,
            paste: { pasted.append($0.id) }, plainPaste: { plain.append($0.id) }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 372),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for _ in 0..<150 where state.completed == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(state.id, target)
        XCTAssertEqual(state.alternative, "берлин")
        XCTAssertEqual(state.query, ",thkby")
        XCTAssertEqual(state.rows.map(\.id), [target])
        try await Task.sleep(for: .milliseconds(180))
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try captureSettingsPreview(host, name: "quick-scoped")
        }
        state.commands.send(.preview)
        state.commands.send(.plain)
        state.commands.send(.paste)
        XCTAssertEqual(preview, [target])
        XCTAssertEqual(plain, [target])
        XCTAssertEqual(pasted, [target])
        XCTAssertEqual(state.rows.first?.content?.value.text, text)
        state.query = "unknown"
        state.commands.send(.paste)
        state.commands.send(.preview)
        XCTAssertEqual(pasted, [target])
        XCTAssertEqual(preview, [target])
        try model.removeRule(saved)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(state.rows.isEmpty)
        XCTAssertEqual(state.completed?.available, false)
        XCTAssertEqual(state.scope, .smart(saved.id))
    }
}
