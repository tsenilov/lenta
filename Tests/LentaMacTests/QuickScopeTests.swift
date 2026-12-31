import AppKit
import Combine
import XCTest
import LentaCore
@testable import Lenta

final class QuickScopeTests: XCTestCase {
    @MainActor func testLateLiteralMatchRequiresExplicitSelectionAfterLayoutSuggestion() throws {
        var replica = Replica(device: "local")
        let suggestion = UUID(), scan = UUID()
        replica.make(.insert(.init(kind: .text, text: "hello", source: "Notes", deviceName: "Mac", fingerprint: "a")), clipID: suggestion)
        replica.make(.insert(.init(kind: .image, text: "scan", source: "Photos", deviceName: "Mac", fingerprint: "b")), clipID: scan)
        let input = QuickSearch.Request(term: "руддщ", scope: .all, rule: nil, available: true, revision: 1, indexGeneration: UUID())
        let state = QuickSelection()
        state.replaceRows([try XCTUnwrap(replica.clips[suggestion])], variant: "hello", input: input)
        state.selectFirstIfNeeded()
        state.completed = input
        XCTAssertEqual(state.id, suggestion)
        state.replaceRows([], variant: nil, input: input)
        let entry = LocalTextIndex.Entry(fingerprint: "b", text: input.term, formatVersion: 2)
        state.includeRecognizedImage(try XCTUnwrap(replica.clips[scan]), entry: entry, term: input.term)
        XCTAssertEqual(state.rows.map(\.id), [scan])
        XCTAssertNil(state.id)
        state.replaceRows(state.rows, variant: nil, input: input)
        state.selectFirstIfNeeded()
        XCTAssertNil(state.id)
        state.move(1)
        XCTAssertEqual(state.id, scan)
        state.id = nil
        state.move(-1)
        XCTAssertEqual(state.id, scan)
    }

    func testTimeScopeRefreshesAtExpiryAndHighlightsRuleForEmptyField() throws {
        var replica = Replica(device: "local")
        let now = Date()
        replica.make(.insert(.init(kind: .text, text: "invoice", source: "Notes", deviceName: "Mac",
                                  copiedAt: now.addingTimeInterval(-86400 + 4), fingerprint: "a")), clipID: UUID())
        var rule = SmartCollection(name: "Today", query: "invoice", filter: .init())
        let untimed = QuickSearch.Request(term: "inv", scope: .smart(rule.id), rule: rule, available: true,
                                          revision: 1, indexGeneration: nil)
        XCTAssertNil(untimed.refreshDelay(for: replica.visible, startedAt: now, now: now))
        XCTAssertEqual(untimed.highlightTerm, "inv")
        rule.filter.period = .day
        let input = QuickSearch.Request(term: "", scope: .smart(rule.id), rule: rule, available: true,
                                       revision: 1, indexGeneration: nil)
        XCTAssertEqual(input.highlightTerm, "invoice")
        let delay = try XCTUnwrap(input.refreshDelay(for: replica.visible, startedAt: now, now: now))
        XCTAssertEqual(delay, 4.1, accuracy: 0.01)
        let clip = try XCTUnwrap(replica.visible.first)
        XCTAssertTrue(input.scope.contains(clip, filter: rule.smartFilter, now: now))
        XCTAssertFalse(input.scope.contains(clip, filter: rule.smartFilter, now: now.addingTimeInterval(delay)))
    }

    func testAnyRuleSkipsPastDeadlinesButRefreshesWhenARowExpiresDuringScan() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var rule = SmartCollection(name: "Today or Notes", query: "", filter: .init())
        rule.filter.period = .day
        rule.conditions.any = true
        rule.conditions.sources = ["Notes"]
        let input = QuickSearch.Request(term: "", scope: .smart(rule.id), rule: rule, available: true,
                                        revision: 1, indexGeneration: nil)
        var replica = Replica(device: "local")
        for (source, offset) in [("Notes", -172800.0), ("Mail", -86400.0 + 2)] {
            replica.make(.insert(.init(kind: .text, text: source, source: source, deviceName: "Mac",
                copiedAt: start.addingTimeInterval(offset), fingerprint: source)), clipID: UUID())
        }
        let filter = rule.smartFilter
        let rows = replica.visible.filter { filter.matches($0, now: start) }
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(try XCTUnwrap(input.refreshDelay(for: rows, startedAt: start, now: start)), 2.1, accuracy: 0.01)
        let end = start.addingTimeInterval(3)
        XCTAssertEqual(input.refreshDelay(for: rows, startedAt: start, now: end), 0.1)
        let remaining = rows.filter { filter.matches($0, now: end) }
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(input.refreshDelay(for: remaining, startedAt: end, now: end), 60)
    }

    func testScopeBeforeLimit() async {
        var local = Replica(device: "local"), remote = Replica(device: "remote")
        let chosen = UUID()
        local.apply(remote.make(.insert(.init(kind: .text, text: "invoice", source: "Notes", deviceName: "Mac",
                                              copiedAt: Date(timeIntervalSince1970: 1), fingerprint: "chosen")), clipID: chosen))
        local.make(.collection("folder"), clipID: chosen)
        local.make(.favorite(true), clipID: chosen)
        for offset in 0..<100 {
            local.make(.insert(.init(kind: .text, text: "invoice", source: "Mail", deviceName: "Mac",
                                     copiedAt: Date(timeIntervalSince1970: Double(offset + 2)), fingerprint: "\(offset)")),
                       clipID: UUID())
        }
        let rows = LibrarySnapshot(replica: local).visible
        XCTAssertEqual(rows.last?.id, chosen)
        var rule = SmartCollection(name: "Notes", query: "", filter: .init())
        rule.conditions.excludedSources = ["Mail"]
        let scopes: [QuickSearch.Scope] = [.collection("folder"), .device("remote"), .favorites, .smart(rule.id)]
        for scope in scopes {
            let hits = await QuickSearch.results(rows, matching: .init(query: "invoice", recognized: [:]),
                                                 scope: scope, filter: rule.smartFilter)
            XCTAssertEqual(hits.map(\.id), [chosen])
        }
    }

    @MainActor func testLateOCRRequiresBothQueriesAndHonorsRuleExclusions() throws {
        var replica = Replica(device: "local")
        let id = UUID()
        replica.make(.insert(.init(kind: .image, text: "scan", source: "Photos", deviceName: "Mac", fingerprint: "a")), clipID: id)
        let clip = try XCTUnwrap(replica.clips[id])
        var rule = SmartCollection(name: "Receipts", query: "order", filter: .init())
        let state = QuickSelection()
        let input = QuickSearch.Request(term: "tea", scope: .smart(rule.id), rule: rule, available: true,
                                        revision: 1, indexGeneration: UUID())
        for text in ["order", "tea", "order tea"] {
            let search = input.search(input.term, entries: [id: .init(fingerprint: "a", text: text, formatVersion: 2)])
            rule.conditions.excludedSources = ["Photos"]
            state.insert(clip, matching: search, scope: input.scope, filter: rule.smartFilter)
            XCTAssertTrue(state.rows.isEmpty)
            rule.conditions.excludedSources = []
            state.insert(clip, matching: search, scope: input.scope, filter: rule.smartFilter)
            XCTAssertEqual(state.rows.count, text == "order tea" ? 1 : 0)
        }
    }

    @MainActor func testQuickCommandsRequireTheCurrentEditorIncludingScopeAndMarkedText() {
        let selection = QuickSelection()
        selection.query = "old"
        let editor = NSTextView()
        editor.string = "new"
        var delivered = [QuickCommand]()
        let subscription = selection.commands.sink { delivered.append($0) }
        defer { subscription.cancel() }
        let commands: [QuickCommand] = [.paste, .plain, .preview, .copy, .move(1), .move(-1)]
        for command in commands { selection.submit(command, editor: editor) }
        XCTAssertTrue(delivered.isEmpty)
        selection.query = editor.string
        for command in commands { selection.submit(command, editor: editor) }
        XCTAssertEqual(delivered, commands)

        selection.openScopes()
        delivered.removeAll()
        selection.submit(.paste, editor: editor)
        XCTAssertTrue(delivered.isEmpty)
        selection.scopeQuery = "scope"
        editor.string = selection.scopeQuery
        selection.submit(.paste, editor: editor)
        XCTAssertEqual(delivered, [.paste])

        editor.setMarkedText("字", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        selection.scopeQuery = editor.string
        XCTAssertTrue(editor.hasMarkedText())
        selection.submit(.paste, editor: editor)
        XCTAssertEqual(delivered, [.paste])
        editor.unmarkText()
        selection.submit(.paste, editor: editor)
        XCTAssertEqual(delivered, [.paste, .paste])
    }

    @MainActor func testLocalPasteBindingsDoNotConsumeSearchTyping() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = KeyboardShortcuts(defaults: defaults)
        let editor = NSTextView()
        let modified: NSEvent.ModifierFlags = [.command, .option]
        for flags in [NSEvent.ModifierFlags(), .shift, modified] {
            let binding = KeyBinding(code: 0, modifiers: flags.rawValue, key: "A")
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "ф", charactersIgnoringModifiers: "ф",
                isARepeat: false, keyCode: 0))
            try keys.set(binding, for: .plainPaste)
            XCTAssertTrue(SearchEditor.allowsPaste(binding, editing: false))
            XCTAssertEqual(QuickCommand.resolve(event, shortcuts: keys), .plain)
            let active = flags == modified
            XCTAssertEqual(SearchEditor.allowsPaste(binding, editing: true), active)
            XCTAssertEqual(QuickCommand.plainPasteKey(keys, editing: true), active ? binding : nil)
            XCTAssertEqual(QuickCommand.resolve(event, shortcuts: keys, editor: editor), active ? .plain : nil)
            XCTAssertNil(QuickCommand.resolve(event, shortcuts: keys, editor: editor, choosingScope: true))
        }
        XCTAssertTrue(SearchEditor.allowsPaste(ShortcutAction.paste.initial, editing: true))
        XCTAssertTrue(SearchEditor.allowsPaste(ShortcutAction.plainPaste.initial, editing: true))
        let enter = KeyBinding(code: 76, modifiers: 0, key: "↵")
        try keys.set(enter, for: .plainPaste)
        XCTAssertNil(QuickCommand.plainPasteKey(keys, editing: true))
    }

    @MainActor func testPreviewAndPlainPasteUsePhysicalKeys() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = KeyboardShortcuts(defaults: defaults)
        func command(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ text: String) throws -> QuickCommand? {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code))
            return QuickCommand.resolve(event, shortcuts: keys)
        }
        XCTAssertEqual(try command(8, .command, "с"), .copy)
        XCTAssertNil(try command(8, [.command, .shift], "С"))
        let copy = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "с", charactersIgnoringModifiers: "с",
            isARepeat: false, keyCode: 8))
        let editor = NSTextView()
        editor.string = "запрос"
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        XCTAssertNil(QuickCommand.resolve(copy, shortcuts: keys, editor: editor))
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertEqual(QuickCommand.resolve(copy, shortcuts: keys, editor: editor), .copy)
        XCTAssertNil(QuickCommand.resolve(copy, shortcuts: keys, editor: editor, choosingScope: true))
        editor.setMarkedText("字", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertNil(QuickCommand.resolve(copy, shortcuts: keys, editor: editor))
        for modifiers in [NSEvent.ModifierFlags(), .shift] {
            let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
            XCTAssertNil(QuickCommand.resolve(enter, shortcuts: keys, editor: editor))
        }
        XCTAssertTrue(PanelSearchPreview.available(keys))
        XCTAssertEqual(try command(16, .command, "н"), .preview)
        XCTAssertNil(try command(49, [], " "))
        XCTAssertEqual(try command(36, [], "\r"), .paste)
        XCTAssertEqual(try command(36, .shift, "\r"), .plain)
        try keys.set(QuickCommand.previewKey, for: .plainPaste)
        XCTAssertNil(try command(36, .shift, "\r"))
        XCTAssertEqual(try command(16, .command, "y"), .plain)
        XCTAssertFalse(QuickCommand.previewAvailable(keys))
        XCTAssertFalse(PanelSearchPreview.available(keys))
        try keys.set(QuickCommand.copyKey, for: .plainPaste)
        XCTAssertFalse(QuickCommand.copyAvailable(keys))
        XCTAssertEqual(try command(8, .command, "с"), .plain)
        editor.unmarkText()
        editor.setSelectedRange(NSRange(location: 0, length: 1))
        XCTAssertNil(QuickCommand.resolve(copy, shortcuts: keys, editor: editor))
    }
}
