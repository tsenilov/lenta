import AppKit
import SwiftUI
import LentaCore

struct RichPreview: NSViewRepresentable {
    let content: ClipContent
    func makeNSView(context: Context) -> RichPreviewScrollView { RichPreviewScrollView() }
    func updateNSView(_ view: RichPreviewScrollView, context: Context) {
        if view.identity != content.fingerprint { view.identity = content.fingerprint; view.source = RichClipboard.document(content); view.fitDocument() }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RichPreviewScrollView, context: Context) -> CGSize? { CGSize(width: proposal.width ?? 600, height: proposal.height ?? 500) }
}

final class RichPreviewScrollView: NSScrollView {
    let text = NSTextView()
    var source = NSAttributedString(string: "")
    var identity = ""
    private var fittedWidth: CGFloat = -1
    override init(frame: NSRect) {
        super.init(frame: frame)
        hasVerticalScroller = true; drawsBackground = true; backgroundColor = .textBackgroundColor
        text.isEditable = false; text.isSelectable = true; text.isRichText = true; text.importsGraphics = false
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]; text.textContainerInset = NSSize(width: 20, height: 20)
        text.textContainer?.widthTracksTextView = true; text.textContainer?.containerSize = NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        text.frame = contentView.bounds; documentView = text
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        if abs(contentView.bounds.width - fittedWidth) > 1 { fitDocument(preservingSelection: true) }
    }
    func fitDocument(preservingSelection: Bool = false) {
        let selection = preservingSelection ? text.selectedRanges : []
        let affinity = text.selectionAffinity
        fittedWidth = contentView.bounds.width
        let width = max(60, fittedWidth - 50), document = NSMutableAttributedString(attributedString: source)
        source.enumerateAttribute(.attachment, in: NSRange(location: 0, length: source.length)) { value, range, _ in
            guard let old = value as? NSTextAttachment,
                  let original = old.image ?? (old.attachmentCell as? NSTextAttachmentCell)?.image,
                  let image = original.copy() as? NSImage else { return }
            let scale = min(1, width / max(1, image.size.width))
            image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let attachment = NSTextAttachment(fileWrapper: old.fileWrapper)
            attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
            attachment.bounds = CGRect(origin: .zero, size: image.size)
            document.addAttribute(.attachment, value: attachment, range: range)
        }
        text.frame.size.width = max(1, fittedWidth)
        text.textContainer?.containerSize = NSSize(width: width + 10, height: CGFloat.greatestFiniteMagnitude)
        text.textStorage?.setAttributedString(document)
        if !selection.isEmpty, selection.allSatisfy({ NSMaxRange($0.rangeValue) <= document.length }) {
            text.setSelectedRanges(selection, affinity: affinity, stillSelecting: false)
        }
    }
}
