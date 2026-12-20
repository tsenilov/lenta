import AppKit
import SwiftUI
import LentaCore

enum QuickSearch {
    static let limit = 100

    static func results(_ records: [Clip], matching search: AppModel.TextSearch) async -> [Clip] {
        var result: [Clip] = []
        for clip in records {
            if Task.isCancelled { return [] }
            guard !clip.deleted, clip.content != nil,
                  search.query.isEmpty || search.matches(clip) else { continue }
            result.append(clip)
            if result.count == limit { break }
        }
        return result
    }
}

enum RecordingPause {
    static func tomorrow(now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.dateInterval(of: .day, for: now)?.end ?? .distantFuture
    }
}

@MainActor final class QuickSearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private var move: ((Int) -> Void)?
    private var submit: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating
        isFloatingPanel = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isRestorable = false
        sharingType = .none
        hidesOnDeactivate = false
    }

    func show(on screen: NSScreen, model: AppModel, paste: @escaping (Clip) -> Void) {
        previewTarget = nil
        let area = screen.visibleFrame
        let width = min(620, area.width - 32), height = min(372, area.height - 32)
        let selection = QuickSelection()
        let root = QuickSearchView(model: model, index: model.textIndex, selection: selection, paste: paste)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        contentView = host
        move = selection.move
        submit = { selection.submissions += 1 }
        setFrame(NSRect(x: area.midX - width / 2, y: area.midY - height / 2 + min(60, (area.height - height) / 4),
                        width: width, height: height), display: true)
        makeKeyAndOrderFront(nil)
    }

    private var previewTarget: UUID?
    var awaitingPreview: Bool { previewTarget != nil }

    func suspendForPreview(target: UUID) {
        previewTarget = target
        orderOut(nil)
    }

    func resumeAfterPreview(target: UUID, targetValid: Bool) {
        guard let previewTarget else { return }
        guard previewTarget == target, targetValid else { dismiss(); return }
        self.previewTarget = nil
        makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        previewTarget = nil
        move = nil
        submit = nil
        orderOut(nil)
        contentView = nil
    }

    override func resignKey() {
        super.resignKey()
        if move != nil && !awaitingPreview { dismiss() }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            switch event.keyCode {
            case 53: dismiss(); return
            case 125, 126: move?(event.keyCode == 125 ? 1 : -1); return
            case 36, 76: if !event.isARepeat { submit?() }; return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

@MainActor final class QuickSelection: ObservableObject {
    @Published var id: UUID?
    @Published var rows: [Clip] = []
    @Published var submissions = 0
    var indexedDuringSearch = Set<UUID>()

    func includeRecognizedImage(_ clip: Clip, entry: LocalTextIndex.Entry?, term: String) {
        guard !term.isEmpty, !clip.deleted, let entry,
              entry.fingerprint == clip.content?.value.fingerprint else { return }
        let position = LibrarySnapshot.position(clip, in: rows)
        guard position < QuickSearch.limit, (position == rows.count || rows[position].id != clip.id),
              entry.text.localizedStandardContains(term) else { return }
        // A late OCR result must never move keyboard focus to another card.
        var updated = rows
        updated.insert(clip, at: position)
        if updated.count > QuickSearch.limit {
            updated.remove(at: updated.last?.id == id ? QuickSearch.limit - 1 : QuickSearch.limit)
        }
        rows = updated
        if id == nil { id = rows.first?.id }
    }

    func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == id } ?? 0
        id = rows[min(rows.count - 1, max(0, current + step))].id
    }
}

struct QuickSearchView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var index: LocalTextIndex
    @ObservedObject var selection: QuickSelection
    let paste: (Clip) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private struct Request: Equatable {
        let term: String
        let revision: Int
        let indexGeneration: UUID?
    }
    @State private var completed: Request?
    private var request: Request {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Request(term: term, revision: model.revision,
                       indexGeneration: !term.isEmpty && index.enabled ? index.generation : nil)
    }

    var body: some View {
        let style = ThemeAppearance(theme: model.theme, scheme: scheme, contrast: contrast)
        let pending = completed?.term != request.term || completed?.indexGeneration != request.indexGeneration
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.tr("Поиск на всех устройствах"), text: $query)
                    .textFieldStyle(.plain).focused($focused).autocorrectionDisabled().privacySensitive()
            }.font(.system(size: 21)).padding(16)
            Divider()
            if pending || selection.rows.isEmpty {
                Text(pending ? L10n.tr("Поиск…") : L10n.tr("Ничего не найдено"))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(selection.rows) { clip in
                                row(clip, accent: style.accent)
                            }
                        }.padding(7)
                    }.onChange(of: selection.id) { _, id in if let id { reader.scrollTo(id) } }
                }
            }
            Divider()
            HStack {
                if !request.term.isEmpty && index.enabled && !index.unindexedImageIDs.isEmpty {
                    Text(L10n.tr("Поиск по изображениям пока неполон"))
                }
                Spacer()
                Text(L10n.tr("↑↓ выбрать · ↵ вставить · Esc закрыть"))
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 30)
        }
        .background(style.canvas, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(style.border))
        .onAppear { focused = true }
        .onChange(of: selection.submissions) {
            if let clip = selection.rows.first(where: { $0.id == selection.id }) { accept(clip) }
        }
        .onReceive(index.indexed) { id in
            let input = request
            guard input.indexGeneration != nil else { return }
            if completed == input { includeImage(id, term: input.term) }
            else { selection.indexedDuringSearch.insert(id) }
        }
        .task(id: request) {
            let input = request
            if !input.term.isEmpty && input.term != completed?.term { try? await Task.sleep(for: .milliseconds(65)) }
            guard !Task.isCancelled else { return }
            // Older OCR completions are in the snapshot. Replay only additions
            // that arrived while scanning, without restarting a long search.
            selection.indexedDuringSearch.removeAll()
            let search = AppModel.TextSearch(query: input.term, recognized: input.indexGeneration != nil ? index.entries : [:])
            let rows = await QuickSearch.results(model.library.visible, matching: search)
            guard !Task.isCancelled, input == request else { return }
            let selectFirst = input.term != completed?.term || !rows.contains(where: { $0.id == selection.id })
            selection.rows = rows
            for id in selection.indexedDuringSearch { includeImage(id, term: input.term) }
            selection.indexedDuringSearch.removeAll()
            if selectFirst { selection.id = selection.rows.first?.id }
            completed = input
        }
    }

    private func includeImage(_ id: UUID, term: String) {
        guard let clip = model.replica.clips[id] else { return }
        selection.includeRecognizedImage(clip, entry: index.entries[id], term: term)
    }

    private func currentResult(_ clip: Clip) -> Clip? {
        guard request == completed, let latest = model.replica.clips[clip.id],
              !latest.deleted, latest.content?.stamp == clip.content?.stamp else { return nil }
        return latest
    }

    private func accept(_ clip: Clip) {
        if let latest = currentResult(clip) { paste(latest) }
    }

    private func row(_ clip: Clip, accent: Color) -> some View {
        let selected = selection.id == clip.id
        let content = clip.content?.value
        let name = CardTextPreview(clip).accessibleName(content?.kind ?? .text)
        let origin = [content?.source, content?.deviceName].compactMap { $0 }.joined(separator: " · ")
        return Button { accept(clip) } label: {
            HStack(spacing: 10) {
                Image(systemName: content?.kind == .image ? "photo" : content?.kind == .link ? "link" : "doc.text")
                    .foregroundStyle(accent).frame(width: 20)
                Text(verbatim: String((clip.title?.value.isEmpty == false ? clip.displayTitle : content?.text ?? "").prefix(160))).lineLimit(1).privacySensitive()
                Spacer()
                Text(verbatim: origin)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 190, alignment: .trailing)
            }.padding(.horizontal, 10).frame(height: 36).contentShape(Rectangle())
                .background(selected ? accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
            .accessibilityLabel([L10n.tr("Вставить"), name, origin].filter { !$0.isEmpty }.joined(separator: " · "))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: Text(L10n.tr("Выбрать"))) {
                if let latest = currentResult(clip) { selection.id = latest.id }
            }
            .accessibilityAction(named: Text(L10n.tr("Быстрый просмотр"))) {
                if let latest = currentResult(clip) { model.previewRequested?(latest) }
            }
    }
}
