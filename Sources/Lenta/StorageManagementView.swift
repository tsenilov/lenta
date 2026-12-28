import SwiftUI
import LentaCore

struct StorageManagementView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    enum Section: Identifiable {
        case history, duplicates, trash
        var id: Self { self }
    }
    @State private var section: Section
    @State private var groups: [HistoryStorage.DuplicateGroup]?
    @State private var selected = Set<UUID>()
    @State private var listing = HistoryStorage.Listing([])
    @State private var items = [TrashItem]()
    @State private var confirmation: Action?
    @State private var preview: Clip?

    init(model: AppModel, showTrash: Bool) {
        self.init(model: model, section: showTrash ? .trash : .history)
    }

    init(model: AppModel, section: Section = .history) {
        self.model = model
        _section = State(initialValue: section)
    }

    private enum Action {
        case erase(Set<UUID>), discard([TrashItem]), merge(HistoryStorage.DuplicateGroup)
        var message: String {
            switch self {
            case .merge(let group):
                return L10n.tr("В корзину на этом Mac переместятся копии ({0}). Удаление синхронизируется.",
                               arguments: [String(group.copies.count)])
            case .erase(let ids):
                return L10n.tr("Карточки исчезнут со всех устройств без корзины. Выбрано: {0}.", arguments: [String(ids.count)])
            case .discard(let items):
                return L10n.tr("Восстановить из корзины будет невозможно. Выбрано: {0}.", arguments: [String(items.count)])
            }
        }
        var label: String {
            if case .merge = self { return L10n.tr("Объединить") }
            return L10n.tr("Удалить навсегда")
        }
    }

    private func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Picker(L10n.tr("Управление диском"), selection: $section) {
                    Text(L10n.tr("Место на диске")).tag(Section.history)
                    Text(L10n.tr("Дубликаты")).tag(Section.duplicates)
                    Text(L10n.tr("Корзина")).tag(Section.trash)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button(L10n.tr("Закрыть")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            switch section {
            case .history: history
            case .duplicates: duplicates
            case .trash: trash
            }
            if let error = model.error {
                ErrorBanner(message: error, pasteboard: model.pasteboard) { model.error = nil }
            }
        }
        .padding(20).frame(width: 640, height: 500)
        .alert(confirmation?.label ?? "", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { action in
            Button(L10n.tr("Отмена"), role: .cancel) {}
            Button(action.label, role: .destructive) {
                switch action {
                case .merge(let group): model.mergeDuplicates(group)
                case .erase(let ids): model.eraseStorageSelection(ids); selected = []
                case .discard(let records): model.discardTrash(records)
                }
            }
        } message: { Text($0.message) }
        .sheet(item: $preview) { clip in
            if let value = clip.content?.value {
                ClipPreviewView(theme: model.theme, content: value, copy: { _ = model.copy(clip, background: true) },
                                close: { preview = nil }, fullscreen: { NSApp.keyWindow?.toggleFullScreen(nil) })
                    .frame(width: 620, height: 430)
            }
        }
    }

    private func label(_ kind: ClipKind) -> String {
        switch kind {
        case .text: return L10n.tr("Текст")
        case .link: return L10n.tr("Ссылки")
        case .code: return L10n.tr("Код")
        case .image: return L10n.tr("Изображения")
        case .files: return L10n.tr("Файлы")
        }
    }

    private var history: some View {
        let totals = listing.totals
        let chosen = selected.compactMap { model.replica.clips[$0] }.filter { model.canClean($0) }
        return VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("Содержимое карточек этого Mac · {0}", arguments: [size(totals.values.reduce(0, +))])).font(.headline)
            HStack {
                ForEach(ClipKind.allCases, id: \.self) { kind in
                    VStack(alignment: .leading) {
                        Text(label(kind)).foregroundStyle(.secondary)
                        Text(size(totals[kind] ?? 0)).monospacedDigit()
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.font(.callout)
            Divider()
            HistoryLimitPicker(model: model)
            Text(L10n.tr("Избранное, коллекции и закреплённые карточки защищены. Сначала показаны самые крупные."))
                .font(.caption).foregroundStyle(.secondary)
            List(listing.rows) { row in
                historyRow(row)
            }
            HStack {
                if !chosen.isEmpty {
                    Text(L10n.tr("Выбрано: {0}", arguments: [String(chosen.count)]) + " · " + size(chosen.reduce(0) { $0 + $1.storageBytes }))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("Удалить навсегда"), role: .destructive) { confirmation = .erase(Set(chosen.map(\.id))) }
                    .disabled(chosen.isEmpty || model.temporaryStorage)
            }
        }
        // OCR progress and selection changes also invalidate this view.
        // Recompute sizes and order only when the history itself changes.
        .onChange(of: model.revision, initial: true) { _, _ in
            listing = HistoryStorage.Listing(model.library.devices[model.deviceID] ?? [])
        }
    }

    private func historyRow(_ row: HistoryStorage.Listing.Row) -> some View {
        HStack {
            if let clip = model.replica.clips[row.id], !clip.deleted {
                let name = CardTextPreview(clip).accessibleName(clip.content?.value.kind ?? .text)
                if model.canClean(clip) {
                    Toggle("", isOn: Binding(get: { selected.contains(clip.id) }, set: { value in
                        if value { selected.insert(clip.id) } else { selected.remove(clip.id) }
                    })).labelsHidden().toggleStyle(.checkbox).accessibilityLabel(L10n.tr("Выбрать") + " · " + name)
                } else { Image(systemName: "lock").foregroundStyle(.secondary) }
                Button { preview = clip } label: {
                    HStack(spacing: 8) {
                        Text(label(clip.content?.value.kind ?? .text))
                        if clip.isFavorite { Image(systemName: "star.fill").foregroundStyle(.orange) }
                        if model.isPinned(clip.id) { Image(systemName: "pin.fill").foregroundStyle(Color.accentColor) }
                        if let name = clip.collection?.value, !name.isEmpty { Image(systemName: "folder").foregroundStyle(.secondary) }
                        Spacer()
                        if let date = clip.content?.value.copiedAt {
                            Text(date, format: .dateTime.day().month().year().hour().minute())
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    }.lineLimit(1).contentShape(Rectangle())
                }.buttonStyle(.plain).help(L10n.tr("Быстрый просмотр"))
                    .accessibilityHint(L10n.tr("Быстрый просмотр") + " · " + name)
                Text(size(row.bytes)).monospacedDigit().frame(minWidth: 75, alignment: .trailing)
            }
        }
    }

    private struct ScanID: Equatable {
        let revision: Int
        let catalog: Int
    }

    private var duplicates: some View {
        let scan = ScanID(revision: model.revision, catalog: model.catalogRevision)
        return VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("Защищённые карточки сохранятся."))
                .font(.callout).foregroundStyle(.secondary)
            List(groups ?? []) { group in
                if let clip = model.replica.clips[group.id], !clip.deleted, let content = clip.content?.value {
                    HStack(spacing: 12) {
                        Button { preview = clip } label: {
                            HStack {
                                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                                Text(verbatim: CardTextPreview(clip).accessibleName(content.kind)).lineLimit(1)
                            }
                        }.buttonStyle(.plain).help(L10n.tr("Быстрый просмотр"))
                        Spacer()
                        Text("×\(group.count)").monospacedDigit().foregroundStyle(.secondary)
                        if group.copies.isEmpty {
                            Label(L10n.tr("Все защищены"), systemImage: "lock")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Button(L10n.tr("Объединить")) { confirmation = .merge(group) }
                                .buttonStyle(.borderless)
                                .disabled(model.temporaryStorage)
                        }
                    }
                }
            }.overlay {
                if groups == nil { ProgressView().controlSize(.small) }
                else if groups?.isEmpty == true { Text(L10n.tr("Дубликатов нет")).foregroundStyle(.secondary) }
            }
        }.task(id: scan) {
            do {
                try await Task.sleep(for: .milliseconds(120))
                let result = try await HistoryStorage.DuplicateGroup.scan(
                    model.library.devices[model.deviceID] ?? [], device: model.deviceID,
                    protectedIDs: model.collectionCatalog.organization?.duplicateProtections ?? []
                )
                if !Task.isCancelled { groups = result }
            } catch is CancellationError {} catch { model.error = error.localizedDescription }
        }.onDisappear { groups = nil }
    }

    private var trash: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("Карточки хранятся 7 дней только на этом Mac. Восстановленная карточка появится в истории как новая."))
                .foregroundStyle(.secondary)
            List(items) { item in
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.title).lineLimit(1)
                        Text(L10n.tr("До {0} · {1}", arguments: [item.expires.formatted(date: .abbreviated, time: .shortened), size(item.bytes)]))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.tr("Восстановить")) { model.restoreTrash(item) }
                        .disabled(item.originalID == nil)
                        .accessibilityLabel(L10n.tr("Восстановить") + " · " + item.title)
                    Button(role: .destructive) { confirmation = .discard([item]) } label: { Image(systemName: "trash") }
                        .help(L10n.tr("Удалить навсегда")).accessibilityLabel(L10n.tr("Удалить навсегда") + " · " + item.title)
                }.buttonStyle(.borderless)
            }.overlay { if items.isEmpty { Text(L10n.tr("Корзина пуста")).foregroundStyle(.secondary) } }
            HStack {
                Text(size(items.reduce(0) { $0 + $1.bytes })).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("Очистить корзину…"), role: .destructive) { confirmation = .discard(items) }.disabled(items.isEmpty)
            }
        }.task(id: model.trashRevision) {
            do {
                let current = try await model.trashItems()
                if !Task.isCancelled { items = current }
            } catch { model.error = error.localizedDescription }
        }
    }
}

/// Reuse exactly the same confirmation policy in settings and the disk manager.
struct HistoryLimitPicker: View {
    @ObservedObject var model: AppModel
    @State private var proposed: Int?

    var body: some View {
        Picker(L10n.tr("Лимит обычной истории"), selection: Binding(get: { model.historyLimitGB }, set: { value in
            if value == 0 { model.setHistoryLimit(0) }
            else if model.historyLimitGB != value { proposed = value }
        })) {
            Text(L10n.tr("Без лимита")).tag(0)
            ForEach([5, 10, 20], id: \.self) { Text(L10n.tr("{0} ГБ", arguments: [String($0)])).tag($0) }
        }.fixedSize()
        .alert(L10n.tr("Включить лимит"), isPresented: Binding(
            get: { proposed != nil }, set: { if !$0 { proposed = nil } }
        ), presenting: proposed) { size in
            Button(L10n.tr("Отмена"), role: .cancel) {}
            Button(L10n.tr("Включить лимит"), role: .destructive) { model.setHistoryLimit(size) }
        } message: { size in
            Text(L10n.tr("При превышении {0} ГБ давно не использованные карточки будут удаляться со всех устройств без корзины.", arguments: [String(size)]))
        }
    }
}
