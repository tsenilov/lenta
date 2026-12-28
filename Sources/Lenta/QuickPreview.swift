import AppKit
import SwiftUI
import PDFKit
import VisionKit
import ImageIO
import LentaCore

@MainActor final class QuickPreviewController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var onClose: (() -> Void)?
    private var currentDraft: PreviewTextDraft?

    var hasHiddenEdits: Bool { window?.isVisible == false && currentDraft?.hasChanges == true }

    /// Never restore another window from this dismissal. Keep only a draft
    /// that would lose work if closed, including an in-flight save or IME edit.
    func hideForPrivacy() {
        onClose = nil
        guard let window else { return }
        (window as? QuickPreviewWindow)?.afterClose = nil
        let preserve = currentDraft?.hasChanges == true
        window.orderOut(nil)
        if !preserve && window.contentView != nil { window.close() }
    }

    /// A global shortcut must not replace an unfinished edit or its paste target.
    func resumeEditedDraft() -> Bool {
        guard let window, currentDraft?.hasChanges == true else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func registerCloseHandler(_ handler: @escaping () -> Void) { onClose = handler }
    func show(_ clip: Clip, model: AppModel, searchQuery: String = "",
              paste: @escaping (Clip, Bool) throws -> Void,
              onClose: @escaping () -> Void = {}) {
        guard let content = clip.content?.value, !resumeEditedDraft() else { return }
        currentDraft?.invalidate()
        registerCloseHandler(onClose)
        if window == nil {
            let area = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 800)
            let size = NSSize(width: min(1000, area.width * 0.82), height: min(760, area.height * 0.82))
            let next = QuickPreviewWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            next.minSize = NSSize(width: 420, height: 300); next.isReleasedWhenClosed = false; next.collectionBehavior = [.fullScreenPrimary]
            next.isRestorable = false
            next.delegate = self; next.center(); window = next
        }
        window?.title = clip.title?.value ?? (content.supportsPlainText ? L10n.tr("Быстрый просмотр") : content.text)
        let draft = PreviewTextDraft(clip)
        currentDraft = draft
        draft?.editor.copySelection = { [weak draft, weak model] in
            guard let draft, let model else { return false }
            return draft.copy(to: model, selectionOnly: true)
        }
        (window as? QuickPreviewWindow)?.draft = draft
        window?.contentView = NSHostingView(rootView: ThemedPreview(model: model) { [weak self] theme in
            ClipPreviewView(theme: theme, content: content, copy: {
                if let draft { draft.copy(to: model) }
                else if let current = model.replica.clips[clip.id], !current.deleted,
                        current.content?.value.fingerprint == content.fingerprint {
                    _ = model.copy(current, background: true)
                }
            },
            close: { [weak self] in self?.window?.close() },
            fullscreen: { [weak self] in self?.window?.toggleFullScreen(nil) },
            draft: draft, save: { draft?.save(to: model) }, paste: { [weak self] in
                guard let draft, !draft.saving, self?.currentDraft === draft else { return }
                draft.send { item, plain in
                    try paste(item, plain)
                    // Once scheduled, do not reopen the shelf over the target app.
                    self?.onClose = nil
                    self?.window?.close()
                }
            })
        })
        NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil)
        if let draft {
            window?.contentView?.layoutSubtreeIfNeeded()
            window?.makeFirstResponder(draft.editor)
            draft.find.revealInitialMatch(in: content.text, query: searchQuery) { [weak model] in
                guard let current = model?.replica.clips[clip.id], !current.deleted else { return false }
                return current.content?.stamp == clip.content?.stamp &&
                    current.content?.value.fingerprint == content.fingerprint
            }
        }
    }
    func windowWillClose(_ notification: Notification) {
        currentDraft?.invalidate()
        currentDraft = nil
        (window as? QuickPreviewWindow)?.draft = nil
        window?.contentView = nil
        let callback = onClose
        onClose = nil
        // AppKit still manages key-window ownership during windowWillClose.
        // Restore the search panel only when the preview has left the screen.
        if let closing = notification.object as? QuickPreviewWindow, closing.isClosing {
            closing.afterClose = callback
        } else {
            callback?()
        }
    }
}

private struct ThemedPreview: View {
    @ObservedObject var model: AppModel
    let preview: (LentaTheme) -> ClipPreviewView

    var body: some View { preview(model.theme) }
}

struct ClipPreviewView: View {
    var theme: LentaTheme = .system
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var style: ThemeAppearance { ThemeAppearance(theme: theme, scheme: scheme, contrast: contrast) }
    let content: ClipContent
    var copy: () -> Void
    var close: () -> Void
    var fullscreen: () -> Void
    var draft: PreviewTextDraft? = nil
    var save: (() -> Void)? = nil
    var paste: (() -> Void)? = nil
    @State private var liveText = false
    @State private var analysisStatus = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SourceAppIcon(content: content, fallback: "doc", tint: .secondary)
                Text(content.source).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).frame(minWidth: 42, alignment: .leading).layoutPriority(-1).help(content.source)
                Spacer()
                if content.kind == .image, !content.isComposite {
                    Button { liveText.toggle(); analysisStatus = "" } label: { Image(systemName: "text.viewfinder").foregroundStyle(liveText ? style.accent : Color.primary) }
                        .accessibilityLabel(L10n.tr("Выделить текст на изображении"))
                        .accessibilityAddTraits(liveText ? .isSelected : [])
                        .help(L10n.tr("Выделить текст на изображении"))
                }
                if let draft, let paste {
                    PreviewTextActions(draft: draft, find: draft.find, copy: copy, save: save, paste: paste)
                } else {
                    Button(L10n.tr("Скопировать"), action: copy)
                }
                Button { fullscreen() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.accessibilityLabel(L10n.tr("На весь экран")).help(L10n.tr("На весь экран"))
                if draft != nil {
                    Button(action: close) { Image(systemName: "xmark") }
                        .accessibilityLabel(L10n.tr("Закрыть")).help(L10n.tr("Закрыть"))
                } else {
                    Button(L10n.tr("Закрыть"), action: close).keyboardShortcut(.cancelAction)
                }
            }.padding(12)
                .background(theme == .system ? Color.clear : style.surface)
            Divider()
            if (content.unresolvedImages ?? 0) > 0 {
                Text(L10n.tr("Источник передал ссылки на {0} изображений без самих файлов. Они не загружаются из сети автоматически.", arguments: [String(describing: content.unresolvedImages ?? 0)]))
                    .font(.caption).foregroundStyle(.orange).padding(10)
            }
            if let draft {
                PreviewFindBar(find: draft.find)
                PreviewTextEditor(draft: draft, theme: theme).frame(maxWidth: .infinity, maxHeight: .infinity)
                PreviewDraftError(draft: draft)
            } else if content.isComposite {
                RichPreview(content: content).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let pdf = content.representations["com.adobe.pdf"] {
                PreviewPDF(data: pdf)
            } else if content.kind == .image, let bytes = RichClipboard.imageBytes(content).first, let image = NSImage(data: bytes) {
                LiveTextPreviewImage(image: image, sourceData: bytes, identity: content.fingerprint, enabled: liveText, status: $analysisStatus).frame(maxWidth: .infinity, maxHeight: .infinity).padding(12)
                    .background(Color(nsColor: .underPageBackgroundColor))
            } else {
                ScrollView(content.kind == .code ? [.horizontal, .vertical] : [.vertical]) {
                    Text(content.text).font(content.kind == .code ? .system(size: 14, design: .monospaced) : theme.typeface(16))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(24)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !analysisStatus.isEmpty { Text(analysisStatus).font(.caption).foregroundStyle(.secondary).padding(8) }
        }.frame(minWidth: 400, minHeight: 260).background(style.canvas)
            .tint(theme == .system ? nil : style.accent)
            .environment(\.locale, L10n.locale)
            .onExitCommand {
                if let find = draft?.find, find.visible { find.close() } else { close() }
            }
            .onKeyPress(.space) {
                guard draft == nil else { return .ignored }
                close()
                return .handled
            }
    }
}
private struct PreviewPDF: NSViewRepresentable {
    let data: Data
    func makeNSView(context: Context) -> PDFView { let v = PDFView(); v.autoScales = true; v.displayMode = .singlePageContinuous; v.document = PDFDocument(data: data); return v }
    func updateNSView(_ view: PDFView, context: Context) {}
}

struct LiveTextPreviewImage: NSViewRepresentable {
    let image: NSImage
    let sourceData: Data
    let identity: String
    let enabled: Bool
    @Binding var status: String
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> FittedPreviewImageView {
        let view = FittedPreviewImageView()
        context.coordinator.view = view
        let overlay = context.coordinator.overlay
        overlay.frame = view.imageView.bounds; overlay.autoresizingMask = [.width, .height]; overlay.trackingImageView = view.imageView
        overlay.preferredInteractionTypes = .textSelection; view.imageView.addSubview(overlay)
        return view
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FittedPreviewImageView, context: Context) -> CGSize? {
        CGSize(width: max(1, proposal.width ?? 400), height: max(1, proposal.height ?? 260))
    }
    func updateNSView(_ view: FittedPreviewImageView, context: Context) {
        let c = context.coordinator
        if c.identity != identity {
            c.reset()
            view.imageView.image = image
            c.identity = identity
        }
        c.overlay.isHidden = !enabled || c.overlay.analysis == nil
        if !enabled { c.reset(); return }
        guard !c.started else { return }
        c.started = true
        let binding = $status
        c.task = Task { @MainActor [weak c] in
            guard !Task.isCancelled else { return }
            binding.wrappedValue = L10n.tr("Распознавание текста…")
            do {
                let analysis = try await NativeTextRecognition.analyze(image, sourceData: sourceData)
                guard !Task.isCancelled, let c else { return }
                c.overlay.analysis = analysis.native
                c.overlay.isHidden = analysis.native == nil
                if analysis.native == nil { c.view?.showTranscript(analysis.transcript) }
                binding.wrappedValue = analysis.hasResults(for: .text) ? L10n.tr("Выделяйте распознанный текст мышью и копируйте как обычно.") : L10n.tr("Текст на изображении не найден.")
            } catch { if !Task.isCancelled { binding.wrappedValue = L10n.tr("Не удалось распознать текст на изображении.") } }
        }
    }
    static func dismantleNSView(_ view: FittedPreviewImageView, coordinator: Coordinator) { coordinator.reset() }
    @MainActor final class Coordinator {
        weak var view: FittedPreviewImageView?
        let overlay = ImageAnalysisOverlayView()
        var identity: String?
        var started = false
        var task: Task<Void, Never>?

        func reset() {
            task?.cancel()
            task = nil
            started = false
            overlay.analysis = nil
            view?.showTranscript("")
        }
    }
}

/// The original bitmap's intrinsic size must never become SwiftUI's minimum size.
/// A neutral container follows the viewport; its image view always fits inside it.
final class FittedPreviewImageView: NSView {
    let imageView = NSImageView()
    private var transcript: NSScrollView?

    func showTranscript(_ text: String) {
        transcript?.removeFromSuperview()
        transcript = nil
        guard !text.isEmpty else { needsLayout = true; return }
        let scroll = NSTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return }
        editor.isRichText = false
        editor.isEditable = false
        editor.isSelectable = true
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.font = .systemFont(ofSize: 15)
        editor.string = text
        addSubview(scroll)
        transcript = scroll
        needsLayout = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageView.imageScaling = .scaleProportionallyUpOrDown; imageView.imageAlignment = .alignCenter
        imageView.frame = bounds; imageView.autoresizingMask = [.width, .height]; addSubview(imageView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override func layout() {
        super.layout()
        guard let transcript else { imageView.frame = bounds; return }
        let split = bounds.divided(atDistance: min(180, bounds.height * 0.35), from: .minYEdge)
        transcript.frame = split.slice
        imageView.frame = split.remainder
    }
}

@MainActor enum NativeTextRecognition {
    struct Result {
        let native: ImageAnalysis?
        let transcript: String

        func hasResults(for types: ImageAnalyzer.AnalysisTypes) -> Bool {
            native?.hasResults(for: types) ?? (types.contains(.text) && !transcript.isEmpty)
        }
    }

    private static var nativeInFlight = false

    static func analyze(_ image: NSImage, sourceData: Data? = nil, timeout: Duration = .seconds(15),
                        native: ((CGImage) async throws -> ImageAnalysis)? = nil) async throws -> Result {
        try Task.checkCancellation()
        let bitmap: CGImage
        if let sourceData {
            // Bound the extra decode for both VisionKit and CPU recognition.
            bitmap = try await Task.detached(priority: .userInitiated) {
                guard let source = CGImageSourceCreateWithData(sourceData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceThumbnailMaxPixelSize: 2048
                      ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
                return thumbnail
            }.value
        } else {
            guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            bitmap = cgImage
        }
        try Task.checkCancellation()
        if let analysis = await liveText(bitmap, timeout: timeout, native: native) {
            try Task.checkCancellation()
            return Result(native: analysis, transcript: analysis.transcript)
        }
        try Task.checkCancellation()
        let text = try await LocalOCR.fast(bitmap)
        try Task.checkCancellation()
        return Result(native: nil, transcript: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // A task group would wait for VisionKit even when it ignores cancellation.
    // Finish the stream on timeout, and discard any later native response.
    private static func liveText(_ bitmap: CGImage, timeout: Duration,
                                 native: ((CGImage) async throws -> ImageAnalysis)?) async -> ImageAnalysis? {
        guard !nativeInFlight, native != nil || ImageAnalyzer.isSupported else { return nil }
        nativeInFlight = true
        let (stream, continuation) = AsyncStream<ImageAnalysis>.makeStream()
        let request = Task {
            // Only the actual return of the native request frees the slot.
            defer { nativeInFlight = false; continuation.finish() }
            guard !Task.isCancelled else { return }
            let analysis: ImageAnalysis?
            if let native { analysis = try? await native(bitmap) }
            else {
                analysis = try? await ImageAnalyzer().analyze(bitmap, orientation: .up,
                    configuration: ImageAnalyzer.Configuration([.text]))
            }
            guard !Task.isCancelled, let analysis, analysis.hasResults(for: .text) else { return }
            continuation.yield(analysis)
        }
        let deadline = Task {
            try await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer {
            deadline.cancel()
            request.cancel()
            continuation.finish()
        }
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }
}

private final class QuickPreviewWindow: NSWindow {
    weak var draft: PreviewTextDraft?
    private var find: PreviewFind? { draft?.find }

    private(set) var isClosing = false
    var afterClose: (() -> Void)?

    // Esc and SwiftUI call close() directly, bypassing windowShouldClose.
    override func close() {
        guard !isClosing, draft?.saving != true else { return }
        isClosing = true
        super.close()
        isClosing = false
        let callback = afterClose
        afterClose = nil
        callback?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let find, event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 36, modifiers == .command, draft?.saving == true { return true }
            if event.keyCode == 3, modifiers == .command || modifiers == [.command, .option] {
                find.show(replacing: modifiers.contains(.option))
                return true
            }
            if find.visible, event.keyCode == 5, modifiers == .command || modifiers == [.command, .shift] {
                find.step(backwards: modifiers.contains(.shift))
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, [UInt16(49), 53].contains(event.keyCode), event.modifierFlags.intersection([.command,.shift,.option,.control]).isEmpty {
            if let text = firstResponder as? NSTextView, text.isEditable,
               (event.keyCode == 49 || text.hasMarkedText()) {
                super.sendEvent(event)
                return
            }
            if !event.isARepeat {
                if event.keyCode == 53, let find, find.visible { find.close() }
                else { close() }
            }
            return
        }
        super.sendEvent(event)
    }
}
