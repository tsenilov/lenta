import AppKit
import SwiftUI
import LentaCore

/// One in-memory editor per preview. Only read the full text on Copy or Paste.
@MainActor final class PreviewTextDraft: NSObject, ObservableObject, NSTextViewDelegate {
    private let original: Clip
    private let undo = UndoManager()
    let scroll = NSTextView.scrollableTextView()
    let editor: NSTextView
    @Published private(set) var error: String?

    init?(_ clip: Clip) {
        guard !clip.deleted, let content = clip.content?.value,
              [.text, .link, .code].contains(content.kind), !content.isComposite,
              !content.hasImages, content.representations["com.adobe.pdf"] == nil,
              let textView = scroll.documentView as? NSTextView else { return nil }
        original = clip
        editor = textView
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
        if content.kind == .code {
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
    }

    func applyFont(_ theme: LentaTheme) {
        guard original.content?.value.kind != .code else { return }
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
    func textDidChange(_ notification: Notification) {
        if error != nil { error = nil }
    }

    /// Keep rich clipboard representations only when their text is still exact.
    func send(_ deliver: (Clip, Bool) throws -> Void) {
        guard !editor.hasMarkedText(), let initialText = original.content?.value.text else { return }
        let text = editor.string
        do {
            if text.utf8.elementsEqual(initialText.utf8) {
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
