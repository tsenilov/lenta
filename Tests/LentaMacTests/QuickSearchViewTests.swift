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

    @MainActor func testPanelPreviewUsesFocusedMatchWithoutChangingSearch() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        for text in ["match one", "match two"] {
            let item = ClipContent(kind: .text, text: text, source: "Notes", deviceName: "Mac", fingerprint: text)
            XCTAssertTrue(model.change(.insert(item), clip: UUID()))
        }
        let editor = NSTextView()
        model.query = "match"
        editor.string = model.query
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "н", charactersIgnoringModifiers: "н",
            isARepeat: false, keyCode: 16))
        var seen = [UUID]()
        model.previewRequested = { clip, term in
            seen.append(clip.id)
            XCTAssertEqual(term, "match")
        }
        for _ in 0..<150 where model.searching { try await Task.sleep(for: .milliseconds(20)) }
        let second = try XCTUnwrap(model.clips.dropFirst().first)
        model.selectCard(second.id)
        let version = board.changeCount
        XCTAssertTrue(PanelSearchPreview.handle(event, editor: editor, model: model))
        XCTAssertEqual(model.query, "match")
        XCTAssertEqual(model.focusedClip?.id, second.id)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 1, length: 2))
        XCTAssertTrue(SearchEditor.isCurrent(nil, query: model.query))
        XCTAssertTrue(SearchEditor.isCurrent(editor, query: model.query))
        editor.setMarkedText("字", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(SearchEditor.isCurrent(editor, query: editor.string))
        XCTAssertFalse(PanelSearchPreview.handle(event, editor: editor, model: model))
        editor.unmarkText()
        editor.string = "unknown"
        XCTAssertFalse(SearchEditor.isCurrent(editor, query: model.query))
        XCTAssertTrue(PanelSearchPreview.handle(event, editor: editor, model: model))
        model.query = editor.string
        XCTAssertTrue(PanelSearchPreview.handle(event, editor: editor, model: model))
        for _ in 0..<150 where model.searching { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(PanelSearchPreview.handle(event, editor: editor, model: model))
        XCTAssertEqual(seen, [second.id])
        XCTAssertEqual(board.changeCount, version)
    }

    @MainActor func testEscapeReturnsToPanelQueryAndSelection() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("WindowServer required") }
        // A preceding window test may have restored the test runner to .prohibited.
        // Match the activation policy of Lenta before asserting AppKit key status.
        let previousPolicy = NSApp.activationPolicy()
        defer { _ = NSApp.setActivationPolicy(previousPolicy) }
        _ = NSApp.setActivationPolicy(.accessory)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        for i in 0..<8 {
            let text = "Задача на завтра \(i)"
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: text, source: "Test",
                deviceName: "Mac", fingerprint: text)), clip: UUID()))
        }
        model.query = "на завтра"
        let panel = ClipboardPanel(contentRect: NSRect(x: 60, y: 70, width: 990, height: 313),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // The command-line XCTest runner does not run NSApplication.run().
        // Dispatch only AppKit window events, never physical input.
        func waitForWindow(_ ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while !ready() && ContinuousClock.now < deadline {
                for _ in 0..<32 {
                    guard let event = NSApp.nextEvent(matching: .appKitDefined, until: .distantPast,
                                                      inMode: .default, dequeue: true) else { break }
                    NSApp.sendEvent(event)
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let host = NSHostingView(rootView: ClipboardView(model: model, panelState: panel.panelState, paste: { _,_ in XCTFail() },
            settings: {}, connectMac: {}, synchronize: {}, searchFocusChanged: { [weak panel] in panel?.searchFocused = $0 }))
        host.sizingOptions = []
        panel.contentView = host
        let preview = QuickPreviewController()
        defer { model.previewRequested = nil; panel.orderOut(nil) }
        panel.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(350))
        let item = try XCTUnwrap(model.clips.last)
        model.selectCard(item.id)
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        XCTAssertTrue(panel.searchFocused)
        let range = NSRange(location: 3, length: 6)
        editor.setSelectedRange(range)
        let version = board.changeCount
        model.previewRequested = { clip, term in
            let selection = editor.selectedRange()
            panel.orderOut(nil)
            preview.show(clip, model: model, searchQuery: term, paste: { _,_ in XCTFail() }) {
                XCTAssertFalse(NSApp.windows.contains { $0.delegate === preview && $0.isVisible })
                panel.makeKeyAndOrderFront(nil)
                panel.restoreSearchSelection(selection, query: "на завтра")
            }
        }
        let command = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "н", charactersIgnoringModifiers: "н",
            isARepeat: false, keyCode: 16))
        XCTAssertTrue(PanelSearchPreview.handle(command, editor: editor, model: model))
        XCTAssertFalse(panel.panelState.isVisible)
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === preview })
        defer { window.close() }
        try await waitForWindow { window.isKeyWindow }
        XCTAssertTrue(window.isKeyWindow)
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        try await waitForWindow {
            panel.isKeyWindow && panel.searchFocused && (panel.firstResponder as? NSTextView)?.selectedRange() == range
        }
        XCTAssertTrue(panel.isKeyWindow)
        XCTAssertTrue(panel.panelState.isVisible)
        XCTAssertTrue(panel.searchFocused)
        XCTAssertEqual(model.query, "на завтра")
        XCTAssertEqual(model.focusedClip?.id, item.id)
        XCTAssertEqual((panel.firstResponder as? NSTextView)?.selectedRange(), range)
        XCTAssertEqual(board.changeCount, version)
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
        var copied = 0
        var pasted = [Clip](), plain = [Clip]()
        let host = NSHostingView(rootView: QuickSearchView(model: model, index: model.textIndex, selection: state,
            paste: { pasted.append($0) }, plainPaste: { plain.append($0) }, didCopy: { copied += 1 }))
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

        let version = board.changeCount
        state.query = "unknown"
        state.commands.send(.copy)
        for _ in 0..<150 where state.completed?.term != state.query { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(state.rows.isEmpty)
        state.commands.send(.copy)
        XCTAssertEqual(board.changeCount, version)
        XCTAssertEqual(copied, 0)
        state.query = "example.org"
        for _ in 0..<150 where state.completed?.term != state.query { try await Task.sleep(for: .milliseconds(20)) }
        state.id = target
        model.recordPasted([target])
        state.commands.send(.copy)
        XCTAssertEqual(copied, 1)
        XCTAssertEqual(board.string(forType: .string), original)
        XCTAssertEqual(board.string(forType: .init("org.lenta.internal")), "1")
        XCTAssertTrue(model.frequentClips.isEmpty)
        XCTAssertEqual(pasted.count, 1)
        XCTAssertEqual(plain.count, 1)
    }
}
