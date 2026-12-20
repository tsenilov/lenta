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
    private var search: Task<Void, Never>?
    private static let highlightLimit = 500

    init(editor: NSTextView) { self.editor = editor }

    func show() {
        visible = true
        focusRequest += 1
    }

    func close() {
        visible = false
        query = ""
        editor.window?.makeFirstResponder(editor)
    }

    func refresh(scroll: Bool = true) {
        search?.cancel()
        if !matches.isEmpty {
            editor.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: editor.fullRange)
            matches = []
        }
        index = 0
        guard visible, !query.isEmpty, editor.fullRange.length <= OperationCodec.maximumTextBytes else { return }
        search = Task { [weak self, query] in
            try? await Task.sleep(for: .milliseconds(65))
            guard !Task.isCancelled, let text = self?.editor.string else { return }
            let worker = Task.detached(priority: .userInitiated) { Self.ranges(in: text, query: query) }
            let found = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, !found.isEmpty,
                  editor.string.utf8.elementsEqual(text.utf8) else { return }
            matches = found
            for range in found.prefix(Self.highlightLimit) { paint(range, current: false) }
            paint(found[0], current: true)
            if scroll { editor.scrollRangeToVisible(found[0]) }
        }
    }

    nonisolated static func ranges(in text: String, query: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let source = text as NSString
        let end = source.length
        var position = 0
        var result: [NSRange] = []
        while position < end, !Task.isCancelled {
            let range = source.range(of: query, options: [.caseInsensitive, .literal],
                                     range: NSRange(location: position, length: end - position))
            guard range.location != NSNotFound, range.length > 0 else { break }
            result.append(range)
            position = NSMaxRange(range)
        }
        return result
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
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.tr("Поиск…"), text: $find.query)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit { find.step(backwards: false) }
                    .onAppear { focused = true }
                    .onChange(of: find.focusRequest) { focused = true }
                if !find.query.isEmpty {
                    Text(find.matches.isEmpty ? "0" : "\(find.index + 1) / \(find.matches.count)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                moveButton(backwards: true)
                moveButton(backwards: false)
                Button { find.close() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel(L10n.tr("Закрыть")).help(L10n.tr("Закрыть") + " (Esc)")
            }
            .buttonStyle(.plain).padding(.horizontal, 18).padding(.vertical, 9)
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
