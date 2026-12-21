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
        var saved = SmartCollection(name: "Билеты", query: "Поезд", filter: .init())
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
        var terms = [String]()
        model.previewRequested = { clip, term in
            preview.append(clip.id)
            terms.append(term)
        }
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
        let version = board.changeCount
        state.commands.send(.preview)
        XCTAssertEqual(terms, ["берлин"])
        XCTAssertEqual(state.query, ",thkby")
        XCTAssertEqual(state.scope, .smart(saved.id))
        XCTAssertEqual(state.id, target)
        XCTAssertEqual(board.changeCount, version)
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
        state.query = ""
        for _ in 0..<150 where state.completed?.term != "" { try await Task.sleep(for: .milliseconds(20)) }
        state.commands.send(.preview)
        XCTAssertEqual(preview, [target, target])
        XCTAssertEqual(terms, ["берлин", "Поезд"])
        state.query = "Берлин Поезд"
        for _ in 0..<150 where state.completed?.term != state.query { try await Task.sleep(for: .milliseconds(20)) }
        let phrase = try XCTUnwrap(state.completed)
        XCTAssertTrue(state.canExpand(phrase))
        state.allWords = true
        for _ in 0..<150 where state.completed?.allWords != true { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(state.id, target)
        XCTAssertFalse(state.canExpand(phrase))
        state.commands.send(.preview)
        XCTAssertEqual(terms.last, "Берлин")
        state.allWords = false
        state.commands.send(.paste)
        XCTAssertEqual(pasted, [target])
        for _ in 0..<150 where state.completed != phrase { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(state.rows.isEmpty)
        state.allWords = true
        state.query = "Поезд"
        XCTAssertFalse(state.allWords)
        try model.removeRule(saved)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(state.rows.isEmpty)
        XCTAssertEqual(state.completed?.available, false)
        XCTAssertEqual(state.scope, .smart(saved.id))
        state.openScopes()
        for _ in 0..<150 where state.candidate != .favorites { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(state.candidate, .favorites)
        XCTAssertEqual(state.scope, .smart(saved.id))
        state.commands.send(.paste)
        XCTAssertEqual(state.scope, .favorites)
        XCTAssertFalse(state.choosingScope)
        XCTAssertEqual(pasted, [target])
    }

    @MainActor func testDisappearingScopeNeverDefaultsToEverywhere() {
        let state = QuickSelection()
        state.scope = .collection("old")
        state.openScopes()
        XCTAssertEqual(state.activeScope(in: [.all, .favorites]), .favorites)
        state.scopeQuery = String(L10n.tr("Везде").prefix(1))
        state.candidate = .collection("old")
        XCTAssertNil(state.activeScope(in: [.all]))
        state.candidate = .all
        XCTAssertEqual(state.activeScope(in: [.all]), .all)
    }

    @MainActor func testScopeChooserFiltersByNameAndConsumesCommands() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        let rule = SmartCollection(name: "Командировки", query: "Поезд", filter: .init())
        try model.saveRule(rule)
        let folder = rule.name.lowercased()
        for n in 0..<30 {
            let id = UUID()
            let content = ClipContent(kind: .text, text: "Поезд № \(n)", source: "Notes", deviceName: "Mac",
                                      fingerprint: id.uuidString)
            XCTAssertTrue(model.change(.insert(content), clip: id))
            XCTAssertTrue(model.change(.collection(n == 29 ? folder : "Folder \(n)"), clip: id))
        }
        let state = QuickSelection()
        state.query = "Поезд"
        let host = NSHostingView(rootView: QuickSearchView(model: model, index: model.textIndex, selection: state,
            paste: { _ in XCTFail("Unexpected paste") }, plainPaste: { _ in XCTFail("Unexpected plain paste") }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 372),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for _ in 0..<150 where state.completed == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(state.id)
        state.openScopes()
        state.scopeQuery = "коман"
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try await Task.sleep(for: .milliseconds(200))
            try captureSettingsPreview(host, name: "quick-chooser")
        }
        state.commands.send(.plain)
        state.commands.send(.move(1))
        XCTAssertEqual(state.candidate, .smart(rule.id))
        state.commands.send(.move(-1))
        XCTAssertEqual(state.candidate, .collection(try XCTUnwrap(model.collectionIdentity(folder))))
        state.commands.send(.move(1))
        state.commands.send(.paste)
        XCTAssertEqual(state.scope, .smart(rule.id))
        XCTAssertFalse(state.choosingScope)
        XCTAssertEqual(state.query, "Поезд")
        state.openScopes()
        state.scopeQuery = "no such folder"
        state.commands.send(.paste)
        XCTAssertTrue(state.choosingScope)
        XCTAssertEqual(state.scope, .smart(rule.id))

        state.scopeQuery = "коман"
        state.commands.send(.move(1))
        state.commands.send(.move(-1))
        XCTAssertEqual(state.candidate, .collection(try XCTUnwrap(model.collectionIdentity(folder))))
        try model.renameCollection(folder, to: "Архив")
        for _ in 0..<150 where state.candidate != .smart(rule.id) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(state.candidate, .smart(rule.id))
        state.commands.send(.paste)
        XCTAssertFalse(state.choosingScope)
        XCTAssertEqual(state.scope, .smart(rule.id))
        XCTAssertEqual(state.query, "Поезд")
    }

    @MainActor func testCleanLinkIsTemporaryAndOnlyAvailableForCurrentResults() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        let target = UUID(), signed = UUID(), unchanged = UUID()
        let original = "https://example.org/a%2Fb?utm_source=mail&q=a+b%20c&gclid=123&q=2#news"
        let cleaned = "https://example.org/a%2Fb?q=a+b%20c&q=2#news"
        for (id, url) in [(signed, "https://example.org/order?utm_source=mail&sig=123"),
                          (unchanged, "https://example.org/docs?lang=en"), (target, original)] {
            let content = ClipContent(kind: .link, text: url, source: "Safari", deviceName: "Mac",
                                      fingerprint: id.uuidString)
            XCTAssertTrue(model.change(.insert(content), clip: id))
        }
        let state = QuickSelection()
        state.query = "example.org"
        var pasted = [Clip](), plain = [Clip]()
        let host = NSHostingView(rootView: QuickSearchView(model: model, index: model.textIndex, selection: state,
            paste: { pasted.append($0) }, plainPaste: { plain.append($0) }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 372),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for _ in 0..<150 where state.completed == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(state.rows.count, 3)
        for id in [signed, unchanged] {
            state.id = id
            state.commands.send(.cleanLink)
        }
        XCTAssertTrue(plain.isEmpty)
        state.id = target
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try await Task.sleep(for: .milliseconds(180))
            try captureSettingsPreview(host, name: "quick-clean-link")
        }
        state.commands.send(.paste)
        state.commands.send(.cleanLink)
        XCTAssertEqual(pasted.map(\.id), [target])
        XCTAssertEqual(pasted.first?.content?.value.text, original)
        XCTAssertEqual(plain.map(\.id), [target])
        let temporary = try XCTUnwrap(plain.first)
        XCTAssertEqual(temporary.content?.value.text, cleaned)
        state.query = "order"
        state.commands.send(.cleanLink)
        XCTAssertEqual(plain.count, 1)
        XCTAssertTrue(model.copy(temporary, plain: true))
        XCTAssertEqual(board.string(forType: .string), cleaned)
        XCTAssertEqual(board.string(forType: .init("org.nspasteboard.TransientType")), "1")
        model.capture(sourceApplication: nil)
        XCTAssertEqual(model.replica.visible.count, 3)
        XCTAssertEqual(model.replica.clips[target]?.content?.value.text, original)
    }
}
