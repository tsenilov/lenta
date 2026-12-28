import AppKit
import SwiftUI
import LentaCore

/// Route native Edit menu actions and shortcuts through the same private
/// clipboard write as the toolbar. Cut must not delete text on failure.
@MainActor final class PreviewEditorTextView: NSTextView {
    var copySelection: (() -> Bool)?

    override func copy(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        _ = copySelection?()
    }

    override func cut(_ sender: Any?) {
        guard isEditable, selectedRange().length > 0, copySelection?() == true else { return }
        delete(sender)
    }
}

/// One in-memory editor per preview. Decorations never enter the pasteboard or undo history.
@MainActor final class PreviewTextDraft: NSObject, ObservableObject, NSTextViewDelegate {
    private let original: Clip
    private var savedText: String?
    private var invalidated = false
    // Copy and paste errors can contain arbitrary details. Only show save errors outside the preview.
    private(set) var saveFailure: String?
    var needsSaveResolution: Bool { !invalidated && (saving || (saveFailure != nil && hasChanges)) }

    func focusVisibleEditor() {
        guard let window = editor.window, window.isVisible, !window.isMiniaturized else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
    }
    @Published private(set) var saving = false
    @Published private(set) var edited = false
    @Published private(set) var saved = false
    private let undo = UndoManager()
    let scroll = PreviewEditorTextView.scrollableTextView()
    let editor: PreviewEditorTextView
    let find: PreviewFind
    private var coloring: Task<Void, Never>?
    @Published private(set) var hasSelection = false
    @Published private(set) var language: PreviewSyntax.Language?
    @Published private(set) var error: String?

    init?(_ clip: Clip) {
        guard !clip.deleted, let content = clip.content?.value,
              [.text, .link, .code].contains(content.kind), !content.isComposite,
              !content.hasImages, content.representations["com.adobe.pdf"] == nil,
              let textView = scroll.documentView as? PreviewEditorTextView else { return nil }
        original = clip
        editor = textView
        find = PreviewFind(editor: textView)
        super.init()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isEditable = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.setAccessibilityLabel(L10n.tr("Редактировать копию…"))
        editor.textContainerInset = NSSize(width: 19, height: 22)
        editor.textColor = .textColor
        language = PreviewSyntax.detect(content.text)
        if content.kind == .code || language != nil {
            editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
            editor.isHorizontallyResizable = true
            editor.textContainer?.widthTracksTextView = false
            editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
        } else {
            editor.font = .systemFont(ofSize: 16)
        }
        editor.string = content.text
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.delegate = self
        editor.allowsUndo = true
        if language != nil { refreshColors(immediate: true) }
    }

    var hasChanges: Bool {
        saving || editor.hasMarkedText() || (differsFromOriginal && !matchesSave)
    }

    private var differsFromOriginal: Bool {
        !editor.string.utf8.elementsEqual((original.content?.value.text ?? "").utf8)
    }

    private var matchesSave: Bool {
        guard let savedText else { return false }
        return editor.string.utf8.elementsEqual(savedText.utf8)
    }

    private func refreshSaveState() {
        let changed = differsFromOriginal
        if changed != edited { edited = changed }
        let matches = changed && matchesSave
        if matches != saved { saved = matches }
    }

    var pasteLabel: String {
        if hasSelection { return L10n.tr("Вставить выбранное") }
        if find.hasInitialHighlight || !find.matches.isEmpty { return L10n.tr("Вставить весь текст") }
        return L10n.tr("Вставить")
    }

    func save(to model: AppModel, asNewCard: Bool = false) {
        guard !invalidated, !saving, !editor.hasMarkedText(), differsFromOriginal, !matchesSave else { return }
        let text = editor.string
        saving = true
        saveFailure = nil
        error = nil
        model.requestPreviewSave(text, from: asNewCard ? nil : original, draft: self) { [self] result in
            defer { saving = false }
            switch result {
            case .invalidText:
                saveFailure = L10n.tr("Нужен непустой текст до 2 МБ.")
            case .sourceUnavailable:
                saveFailure = L10n.tr("Выберите доступные карточки.")
            case .temporaryStorage:
                saveFailure = L10n.tr("История временно хранится в памяти до выхода из Lenta. Локальный архив не изменён. ")
            case .failed:
                saveFailure = L10n.tr("Не удалось сохранить карточку.")
            case .saved:
                savedText = text
                refreshSaveState()
            }
            error = saveFailure
        }
    }

    func invalidate() {
        invalidated = true
        coloring?.cancel()
        find.invalidate()
        editor.copySelection = nil
    }

    @discardableResult func copy(to model: AppModel, selectionOnly: Bool = false) -> Bool {
        var copied = false
        send { item, plain in
            guard let current = model.replica.clips[original.id], !current.deleted,
                  current.content?.value.fingerprint == original.content?.value.fingerprint else {
                throw LentaError.message(L10n.tr("Выберите доступные карточки."))
            }
            // Native Copy of a whole selection is plain text, even on a rich original.
            let value = selectionOnly && !plain
                ? CardTextTools.temporaryCopy(of: original, text: editor.string) : item
            guard model.copy(value, plain: plain || selectionOnly, background: true) else {
                throw LentaError.message(model.error ?? L10n.tr("Не удалось записать содержимое в буфер обмена."))
            }
            copied = true
        }
        return copied
    }

    func applyFont(_ theme: LentaTheme) {
        guard !editor.isHorizontallyResizable else { return }
        let system = NSFont.systemFont(ofSize: 16)
        let font: NSFont
        switch theme {
        case .system, .goldenGate: font = system
        case .eleven: font = NSFont(name: "Avenir Next", size: 16) ?? system
        case .cinnamonBun:
            font = system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 16) } ?? system
        }
        if editor.font != font { editor.font = font }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }
    func textViewDidChangeSelection(_ notification: Notification) {
        let selection = editor.selectedRange().length > 0
        if selection != hasSelection { hasSelection = selection }
    }

    func textDidChange(_ notification: Notification) {
        refreshSaveState()
        find.clearInitialMatch()
        if error != nil { error = nil }
        if find.visible { find.refresh(scroll: false) }
        refreshColors(immediate: false)
    }

    private func refreshColors(immediate: Bool) {
        coloring?.cancel()
        if editor.fullRange.length > PreviewSyntax.maxLength {
            if language != nil {
                language = nil
                editor.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: editor.fullRange)
            }
            return
        }
        coloring = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(140)) }
            guard !Task.isCancelled, let text = self?.editor.string else { return }
            let initialMode = immediate ? self?.language : nil
            let worker = Task.detached(priority: .userInitiated) {
                let mode = initialMode ?? PreviewSyntax.detect(text)
                return (mode, mode.map { PreviewSyntax.tokens(in: text, language: $0) } ?? [])
            }
            let (mode, tokens) = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, mode != nil || language != nil,
                  editor.string.utf8.elementsEqual(text.utf8) else { return }
            if language != mode { language = mode }
            guard let layout = editor.layoutManager else { return }
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: editor.fullRange)
            for token in tokens {
                layout.addTemporaryAttribute(.foregroundColor, value: token.kind.color, forCharacterRange: token.range)
            }
        }
    }

    /// Keep rich clipboard representations only when their text is still exact.
    func send(_ deliver: (Clip, Bool) throws -> Void) {
        guard !editor.hasMarkedText(), let initialText = original.content?.value.text else { return }
        let ranges = editor.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        let source = editor.string as NSString
        let text = ranges.isEmpty ? editor.string : ranges.map { source.substring(with: $0) }.joined(separator: "\n")
        do {
            if (ranges.isEmpty || ranges == [editor.fullRange]) && text.utf8.elementsEqual(initialText.utf8) {
                try deliver(original, false)
            } else {
                guard CardText.valid(text) else {
                    throw LentaError.message(L10n.tr("Нужен непустой текст до 2 МБ."))
                }
                try deliver(CardTextTools.temporaryCopy(of: original, text: text), true)
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

struct PreviewTextEditor: NSViewRepresentable {
    let draft: PreviewTextDraft
    let theme: LentaTheme
    func makeNSView(context: Context) -> NSScrollView { draft.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) { draft.applyFont(theme) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 600, height: proposal.height ?? 500)
    }
}

struct PreviewDraftError: View {
    @ObservedObject var draft: PreviewTextDraft
    var body: some View {
        if let message = draft.error {
            Text(message).font(.callout).foregroundStyle(.secondary).padding(8)
        }
    }
}

struct PreviewTextActions: View {
    @ObservedObject var draft: PreviewTextDraft
    @ObservedObject var find: PreviewFind
    let copy: () -> Void
    let save: (() -> Void)?
    let paste: () -> Void

    var body: some View {
        let label = draft.pasteLabel
        if let language = draft.language {
            Text(language.rawValue).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Button { draft.find.show() } label: { Image(systemName: "magnifyingglass") }
            .accessibilityLabel(L10n.tr("Поиск")).help(L10n.tr("Поиск") + " (⌘F)")
        if let save, draft.edited || draft.saving {
            let title = draft.saved ? L10n.tr("Карточка сохранена") : L10n.tr("Сохранить весь текст как новую карточку")
            Button(action: save) {
                Image(systemName: draft.saved ? "checkmark.circle" : "plus.square.on.square")
            }
            .disabled(draft.saving || draft.saved)
            .accessibilityLabel(title).help(title)
        }
        Button(action: copy) { Image(systemName: "doc.on.doc") }
            .accessibilityLabel(L10n.tr("Скопировать")).help(L10n.tr("Скопировать"))
        Button(action: paste) {
            ViewThatFits(in: .horizontal) {
                Text(label).fixedSize()
                Image(systemName: "doc.on.clipboard")
            }
        }.keyboardShortcut(.return, modifiers: .command)
            .disabled(draft.saving)
            .buttonStyle(.borderedProminent)
            .accessibilityLabel(label).help(label + " (⌘↩)")
    }
}
