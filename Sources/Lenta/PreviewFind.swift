import AppKit
import SwiftUI
import LentaCore

/// Search stays inside this window, including the query (no shared Find pasteboard).
@MainActor final class PreviewFind: ObservableObject {
    let editor: NSTextView
    @Published private(set) var visible = false
    @Published private(set) var focusRequest = 0
    @Published var query = "" { didSet { refresh() } }
    @Published private(set) var index = 0
    @Published private(set) var matches: [NSRange] = []
    @Published private(set) var hasMore = false
    @Published private(set) var replacing = false
    @Published var replacement = "" { didSet { replacementError = nil } }
    @Published private(set) var replacementError: String?
    private var snapshot: String?
    private var search: Task<Void, Never>?
    @Published private(set) var hasInitialHighlight = false
    private var initialMatch: Task<Void, Never>?
    private var invalidated = false
    private static let highlightLimit = 500
    // Bound both the result buffer and the number of Foundation searches on dense text.
    nonisolated static let matchLimit = 5_000

    init(editor: NSTextView) { self.editor = editor }

    deinit { search?.cancel(); initialMatch?.cancel() }

    func invalidate() {
        invalidated = true
        clearInitialMatch()
        search?.cancel()
        search = nil
    }

    /// One temporary decoration, independent of the Find/Replace query and selection.
    func revealInitialMatch(in text: String, query: String, isCurrent: @escaping () -> Bool) {
        guard !invalidated, !visible, !query.isEmpty else { return }
        clearInitialMatch()
        initialMatch = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                SearchMatch.previewRange(in: text, query: query)
            }
            let hit = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, let hit, isCurrent(), !editor.hasMarkedText(),
                  editor.selectedRange() == NSRange(location: 0, length: 0),
                  editor.string.utf8.elementsEqual(text.utf8) else { return }
            paint(hit, current: true)
            hasInitialHighlight = true
            editor.scrollRangeToVisible(hit)
        }
    }

    func clearInitialMatch() {
        guard let initialMatch else { return }
        initialMatch.cancel()
        self.initialMatch = nil
        if hasInitialHighlight { hasInitialHighlight = false }
        editor.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: editor.fullRange)
    }

    func show(replacing: Bool = false) {
        clearInitialMatch()
        self.replacing = replacing
        visible = true
        focusRequest += 1
    }

    func close() {
        visible = false
        replacing = false
        replacement = ""
        query = ""
        editor.window?.makeFirstResponder(editor)
    }

    func refresh(scroll: Bool = true, startingAt location: Int = 0) {
        search?.cancel()
        snapshot = nil
        replacementError = nil
        guard !invalidated else { return }
        if hasMore { hasMore = false }
        if !matches.isEmpty {
            editor.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: editor.fullRange)
            matches = []
        }
        index = 0
        guard visible, !query.isEmpty, editor.fullRange.length <= OperationCodec.maximumTextBytes else { return }
        search = Task { [weak self, query] in
            try? await Task.sleep(for: .milliseconds(65))
            guard !Task.isCancelled, let text = self?.editor.string else { return }
            // Look ahead one match so exactly 5,000 results still show an exact count.
            let worker = Task.detached(priority: .userInitiated) {
                Self.ranges(in: text, query: query, limit: Self.matchLimit + 1)
            }
            let found = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, !found.isEmpty,
                  editor.string.utf8.elementsEqual(text.utf8) else { return }
            snapshot = text
            hasMore = found.count > Self.matchLimit
            matches = hasMore ? Array(found.prefix(Self.matchLimit)) : found
            for range in found.prefix(Self.highlightLimit) { paint(range, current: false) }
            index = matches.firstIndex { $0.location >= location } ?? 0
            paint(matches[index], current: true)
            if scroll { editor.scrollRangeToVisible(matches[index]) }
        }
    }

    nonisolated static func ranges(in text: String, query: String, limit: Int = matchLimit) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let source = text as NSString
        let end = source.length
        var position = 0
        var result: [NSRange] = []
        while position < end, result.count < limit, !Task.isCancelled {
            let range = source.range(of: query, options: [.caseInsensitive, .literal],
                                     range: NSRange(location: position, length: end - position))
            guard range.location != NSNotFound, range.length > 0 else { break }
            result.append(range)
            position = NSMaxRange(range)
        }
        return result
    }

    func replace(all: Bool) {
        guard replacing, !invalidated, !editor.hasMarkedText(), editor.isEditable,
              matches.indices.contains(index), !all || !hasMore,
              let snapshot, editor.string.utf8.elementsEqual(snapshot.utf8) else { return }
        let targets = all ? matches : [matches[index]]
        let source = snapshot as NSString
        // Bound the expansion before building the result, even for thousands of matches.
        guard replacement.utf8.count <= OperationCodec.maximumTextBytes / targets.count else {
            replacementError = L10n.tr("Нужен непустой текст до 2 МБ.")
            return
        }
        var result = ""
        var start = 0
        for range in targets {
            result += source.substring(with: NSRange(location: start, length: range.location - start))
            result += replacement
            start = NSMaxRange(range)
        }
        result += source.substring(from: start)
        guard CardText.valid(result) else {
            replacementError = L10n.tr("Нужен непустой текст до 2 МБ.")
            return
        }
        // A single native edit gives Replace All one undo step. Collapse any old
        // selection so the paste action delivers the complete draft.
        let next = all ? 0 : matches[index].location + replacement.utf16.count
        let range = all ? editor.fullRange : matches[index]
        let inserted = all ? result : replacement
        // Return in the replacement field can be repeated without typing into the draft.
        if all { editor.window?.makeFirstResponder(editor) }
        editor.breakUndoCoalescing()
        guard editor.shouldChangeText(in: range, replacementString: inserted) else { return }
        editor.replaceCharacters(in: range, with: inserted)
        editor.didChangeText()
        editor.breakUndoCoalescing()
        editor.setSelectedRange(NSRange(location: next, length: 0))
        refresh(startingAt: next)
    }

    func step(backwards: Bool) {
        guard !matches.isEmpty else { return }
        if index < Self.highlightLimit { paint(matches[index], current: false) }
        else { editor.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: matches[index]) }
        index = (index + (backwards ? matches.count - 1 : 1)) % matches.count
        paint(matches[index], current: true)
        editor.scrollRangeToVisible(matches[index])
    }

    private func paint(_ range: NSRange, current: Bool) {
        let color = current ? NSColor.systemOrange.withAlphaComponent(0.55) : NSColor.systemYellow.withAlphaComponent(0.32)
        editor.layoutManager?.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: range)
    }
}

extension NSTextView {
    var fullRange: NSRange { NSRange(location: 0, length: textStorage?.length ?? 0) }
}

struct PreviewFindBar: View {
    @ObservedObject var find: PreviewFind
    @FocusState private var focused: Bool
    var body: some View {
        if find.visible {
            HStack(spacing: 10) {
                Button { find.show(replacing: !find.replacing) } label: {
                    Image(systemName: find.replacing ? "chevron.down" : "chevron.right")
                }.accessibilityLabel(L10n.tr("Поиск и замена")).help(L10n.tr("Поиск и замена") + " (⌥⌘F)")
                TextField(L10n.tr("Поиск…"), text: $find.query)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit { find.step(backwards: false) }
                    .onAppear { focused = true }
                    .onChange(of: find.focusRequest) { focused = true }
                if !find.query.isEmpty {
                    Text(find.matches.isEmpty ? "0" : "\(find.index + 1) / \(find.matches.count)\(find.hasMore ? "+" : "")")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                moveButton(backwards: true)
                moveButton(backwards: false)
                Button { find.close() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel(L10n.tr("Закрыть")).help(L10n.tr("Закрыть") + " (Esc)")
            }
            .buttonStyle(.plain).padding(.horizontal, 18).padding(.vertical, 9)
            if find.replacing {
                HStack(spacing: 10) {
                    TextField(L10n.tr("Заменить на…"), text: $find.replacement)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { find.replace(all: false) }
                    Button(L10n.tr("Заменить")) { find.replace(all: false) }.disabled(find.matches.isEmpty)
                    Button(L10n.tr("Заменить все")) { find.replace(all: true) }
                        .disabled(find.hasMore || find.matches.isEmpty)
                }
                .controlSize(.small).padding(.horizontal, 18).padding(.bottom, 8)
                if let message = find.replacementError ?? (find.hasMore ? L10n.tr("Слишком много совпадений. Уточните поиск.") : nil) {
                    Text(message).font(.caption).foregroundStyle(.secondary).padding(.bottom, 6)
                }
            }
            Divider()
        }
    }

    private func moveButton(backwards: Bool) -> some View {
        let label = backwards ? L10n.tr("Предыдущее совпадение") : L10n.tr("Следующее совпадение")
        return Button { find.step(backwards: backwards) } label: {
            Image(systemName: backwards ? "chevron.up" : "chevron.down")
        }.disabled(find.matches.isEmpty).accessibilityLabel(label)
            .help(label + (backwards ? " (⇧⌘G)" : " (⌘G)"))
    }
}
