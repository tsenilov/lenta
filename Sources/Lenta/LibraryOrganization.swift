import AppKit
import LentaCore
import SwiftUI

extension SmartCollection {
    var destination: String { "device:@smart/" + id.uuidString }
}

extension AppModel {
    static let inbox = "device:@inbox"
    var smartCollections: [SmartCollection] { collectionCatalog.organization?.smartCollections ?? [] }
    func smartCollection(in destination: String, catalog: CollectionCatalog? = nil) -> SmartCollection? {
        let prefix = "device:@smart/"
        guard destination.hasPrefix(prefix), let id = UUID(uuidString: String(destination.dropFirst(prefix.count))) else { return nil }
        return (catalog ?? collectionCatalog).organization?.smartCollection(id: id)
    }
    var selectedRule: SmartCollection? {
        smartCollection(in: section)
    }
    var activeRule: SmartCollection? { selectedRule }

    enum RuleConflict {
        case changed, deleted

        var message: String {
            switch self {
            case .changed: return L10n.tr("Коллекция изменена. Укажите другое имя для копии.")
            case .deleted: return L10n.tr("Коллекция удалена. Укажите другое имя для копии.")
            }
        }
    }

    func ruleConflict(for id: UUID) -> RuleConflict? {
        guard let original = editingRule, original.id == id else { return nil }
        let catalog = collectionCatalog.organization
        // A menu can still hold the old rule when synchronization completes
        // before its action opens the editor and captures the current stamp.
        guard let current = catalog?.smartCollection(id: id) else {
            return newRuleID == id ? nil : .deleted
        }
        guard newRuleID != id, current == original,
              catalog?.smartCollectionStamp(id: id) == editingRuleStamp else { return .changed }
        return nil
    }

    func saveRule(_ draft: SmartCollection, asCopy: Bool = false) throws {
        // Recheck synchronously because the catalog can change before SwiftUI redraws.
        let rule = SmartCollection(saving: draft, asCopy: asCopy)
        if asCopy {
            guard let original = editingRule, original.id == draft.id, original.normalizedName != rule.name else {
                throw LentaError.message(L10n.tr("Укажите другое название коллекции."))
            }
        } else if let conflict = ruleConflict(for: draft.id) {
            throw LentaError.message(conflict.message)
        }
        guard rule.valid else { throw LentaError.message(L10n.tr("Укажите название и хотя бы одно условие поиска.")) }
        guard !collections.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == rule.name }),
              !smartCollections.contains(where: { $0.id != rule.id && $0.normalizedName == rule.name }) else {
            throw LentaError.message(L10n.tr("Коллекция с таким названием уже существует."))
        }
        try updateOrganization(.save(rule))
        openSection(rule.destination)
    }
    func removeRule(_ rule: SmartCollection) throws {
        try updateOrganization(.remove(rule.id))
    }
    func isPinned(_ id: UUID) -> Bool { collectionCatalog.organization?.isPinned(id) == true }
    func setPinned(_ id: UUID, _ enabled: Bool) throws {
        guard let clip = replica.clips[id], !clip.deleted, clip.content != nil else { throw HistoryError.invalidOperation }
        try updateOrganization(.pin(id, enabled))
    }

    var inboxClips: [Clip] {
        let deliveries = collectionCatalog.organization?.deliveries(to: deviceID) ?? []
        var seen = Set<UUID>()
        return deliveries.compactMap { item in
            guard !dismissedDeliveries.contains(item.id), let clip = replica.clips[item.clip], !clip.deleted,
                  clip.content != nil, seen.insert(clip.id).inserted else { return nil }
            return clip
        }
    }

    func sendCard(_ id: UUID, to target: String) throws {
        guard canUseGoogleDrive, otherDevices.contains(where: { $0.id == target }),
              let clip = replica.clips[id], !clip.deleted, clip.content != nil else { throw HistoryError.invalidOperation }
        try updateOrganization(.send(id, target))
    }
    func renameCard(_ id: UUID, to input: String) throws {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= 120, !name.contains(where: \.isNewline) else {
            throw LentaError.message(L10n.tr("Название должно помещаться в одну строку до 120 символов."))
        }
        guard let clip = replica.clips[id], !clip.deleted, clip.content != nil else { throw HistoryError.invalidOperation }
        if name != (clip.title?.value ?? "") { requestChange(.title(name), clip: id) }
    }
}

/// A draft never changes the shelf's search or selection. Naming the draft
/// doesn't invalidate the scan, and the snapshot is taken only after debounce.
struct SmartMatchPreview: Equatable, Sendable {
    let query: String
    let filter: SmartFilter
    private let revision: Int
    private let indexReset: Int
    private let minute: Int

    @MainActor init(_ rule: SmartCollection, model: AppModel, now: Date = Date()) {
        query = rule.query.trimmingCharacters(in: .whitespacesAndNewlines)
        filter = rule.smartFilter
        revision = model.revision
        indexReset = query.isEmpty ? 0 : model.indexResetRevision
        minute = filter.period == .all ? 0 : Int(now.timeIntervalSince1970 / 60)
    }

    struct Result: Sendable {
        var count = 0
        var pending = Set<UUID>()
        private(set) var recent: [(id: UUID, date: Date)] = []

        mutating func record(_ clip: Clip) {
            guard let date = clip.content?.value.copiedAt else { return }
            count += 1
            let position = recent.firstIndex {
                date > $0.date || (date == $0.date && clip.id.uuidString < $0.id.uuidString)
            } ?? recent.count
            guard position < 3 else { return }
            if recent.count == 3 { recent.removeLast() }
            recent.insert((clip.id, date), at: position)
        }

        func examples(in records: [UUID: Clip]) -> [SmartMatchExample] {
            recent.compactMap { item in
                guard let clip = records[item.id], !clip.deleted, let content = clip.content?.value,
                      content.copiedAt == item.date else { return nil }
                return SmartMatchExample(clip, content: content)
            }
        }

        mutating func include(_ id: UUID, entry: LocalTextIndex.Entry?, clip: Clip?, query: String) {
            guard pending.remove(id) != nil, let entry, let clip, !clip.deleted,
                  entry.fingerprint == clip.content?.value.fingerprint else { return }
            if entry.text.localizedStandardContains(query) { record(clip) }
        }
    }

    // Nonisolated async work inherits SwiftUI task cancellation. No sorting,
    // visible-section projection, or decoded clipboard data on the main actor.
    func scan(_ records: [UUID: Clip], recognized: [UUID: LocalTextIndex.Entry],
              unindexed: Set<UUID>, now: Date = Date()) async throws -> Result {
        let search = AppModel.TextSearch(query: query, recognized: recognized)
        var result = Result()
        for clip in records.values {
            try Task.checkCancellation()
            guard !clip.deleted, filter.matches(clip, now: now) else { continue }
            if query.isEmpty || search.matches(clip) { result.record(clip) }
            else if unindexed.contains(clip.id) { result.pending.insert(clip.id) }
        }
        return result
    }
}

struct SmartMatchExample: Identifiable {
    let id: UUID
    let date: Date
    let symbol: String
    let title: String
    let detail: String

    fileprivate init(_ clip: Clip, content: ClipContent) {
        id = clip.id
        date = content.copiedAt
        let host = Self.domain(content)
        let fallback: String
        switch host == nil ? content.kind : .link {
        case .link: symbol = "link"; fallback = host ?? L10n.tr("Ссылка")
        case .text: symbol = "text.alignleft"; fallback = L10n.tr("Текст")
        case .code: symbol = "chevron.left.forwardslash.chevron.right"; fallback = L10n.tr("Код")
        case .image: symbol = "photo"; fallback = L10n.tr("Изображение")
        case .files: symbol = "folder"; fallback = L10n.tr("Файлы")
        }
        // Never use displayTitle here. Its fallback is raw clipboard text.
        let name = clip.title?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        title = name.isEmpty || name.contains("://") || name.contains("?") || name.contains("#") ? fallback : name
        detail = title == host ? content.source : host ?? content.source
    }

    private static func domain(_ content: ClipContent) -> String? {
        guard content.kind == .link || content.kind == .text else { return nil }
        let value: String
        if let data = content.representations["public.url"] {
            guard data.count <= 8192, let url = String(data: data, encoding: .utf8) else { return nil }
            value = url
        } else {
            guard content.text.utf8.count <= 8192 else { return nil }
            value = content.text
        }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host?.lowercased(),
              !host.isEmpty, host.allSatisfy({ $0.isLetter || $0.isNumber || ".-:[]".contains($0) })
        else { return nil }
        return host
    }
}

struct SmartMatchExamples: View {
    let examples: [SmartMatchExample]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("Последние совпадения")).font(.headline)
            ForEach(examples) { example in
                HStack(spacing: 10) {
                    Image(systemName: example.symbol).foregroundStyle(.secondary).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: example.title).fontWeight(.medium)
                        Text(verbatim: example.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(example.date, format: .dateTime.day().month().hour().minute())
                        .font(.caption).foregroundStyle(.secondary).fixedSize()
                }
            }
        }.lineLimit(1).frame(width: 288, alignment: .leading).padding(14)
    }
}

private struct SmartMatchLabel: View {
    @ObservedObject var model: AppModel
    let rule: SmartCollection
    @State private var completed: SmartMatchPreview?
    @State private var result = SmartMatchPreview.Result()
    @State private var showingExamples = false
    @State private var indexedDuringScan = Set<UUID>()

    var body: some View {
        TimelineView(.everyMinute) { context in
            let input = SmartMatchPreview(rule, model: model, now: context.date)
            HStack(spacing: 4) {
                let available = completed == input && result.count > 0
                Button { showingExamples.toggle() } label: {
                    HStack(spacing: 4) {
                        Text(L10n.tr("Совпадений: {0}", arguments: [completed == input ? String(result.count) : "…"]))
                            .monospacedDigit().lineLimit(1)
                        if available { Image(systemName: "chevron.down").font(.caption2) }
                    }
                }
                .buttonStyle(.plain).disabled(!available)
                .accessibilityIdentifier("lenta.smart.matches")
                .help(L10n.tr("Последние совпадения"))
                .popover(isPresented: $showingExamples) {
                    if available {
                        SmartMatchExamples(examples: result.examples(in: model.replica.clips))
                            .font(.body).foregroundStyle(.primary)
                    }
                }
                .onChange(of: input) { showingExamples = false }
                if completed == input && !result.pending.isEmpty {
                    Image(systemName: "text.viewfinder")
                        .accessibilityLabel(L10n.tr("Поиск по изображениям пока неполон"))
                        .help(L10n.tr("Поиск по изображениям пока неполон"))
                }
            }.font(.callout).foregroundStyle(.secondary)
            .onReceive(model.textIndex.indexed) { id in
                guard !input.query.isEmpty else { return }
                if completed == input { include(id, in: input) }
                else { indexedDuringScan.insert(id) }
            }
            .task(id: input) {
                do {
                    try await Task.sleep(for: .milliseconds(100))
                    indexedDuringScan.removeAll()
                    let index = model.textIndex
                    let useOCR = !input.query.isEmpty && index.enabled
                    let snapshot = try await input.scan(model.replica.clips, recognized: useOCR ? index.entries : [:],
                                                        unindexed: useOCR ? index.unindexedImageIDs : [])
                    guard !Task.isCancelled, input == SmartMatchPreview(rule, model: model) else { return }
                    result = snapshot
                    for id in indexedDuringScan { include(id, in: input) }
                    indexedDuringScan.removeAll()
                    completed = input
                } catch { return }
            }
        }
    }

    private func include(_ id: UUID, in input: SmartMatchPreview) {
        result.include(id, entry: model.textIndex.entries[id], clip: model.replica.clips[id], query: input.query)
    }
}

/// Uses the same filters as the library. Edits stay here until Save.
struct SmartCollectionEditor: View {
    @ObservedObject var model: AppModel
    @State var draft: SmartCollection
    @Environment(\.dismiss) private var dismiss
    @FocusState private var naming: Bool
    @State private var error = ""
    @State private var expanded = false

    @State private var applicationList: Bool?

    private func applicationMenu(excluding: Bool) -> some View {
        let options = draft.conditions
        let selected = excluding ? options.excludedSources : options.sources
        let known = model.library.sources
        let missing = selected.filter { known[$0] == nil }.map { (id: $0, name: $0) }
        let empty = excluding ? L10n.tr("Без исключений") : L10n.tr("Все приложения")
        let title = selected.first.map { selected.count == 1 ? (known[$0] ?? $0) :
            L10n.tr("Выбрано: {0}", arguments: [String(selected.count)]) } ?? empty
        let apps = model.filterSources + missing
        return Button { applicationList = excluding } label: {
            HStack {
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
            }
        }.accessibilityLabel(excluding ? L10n.tr("Кроме приложений") : L10n.tr("Приложение"))
        .accessibilityValue(title)
        .popover(isPresented: Binding(get: { applicationList == excluding }, set: {
            if !$0 { applicationList = nil }
        })) {
            VStack(alignment: .leading, spacing: 8) {
                Button(empty) {
                    if excluding { draft.conditions.excludedSources = [] }
                    else { draft.conditions.sources = [] }
                }
                .buttonStyle(.link)
                if !apps.isEmpty { Divider() }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(apps, id: \.id) { app in
                            Toggle(app.name, isOn: Binding(get: { selected.contains(app.id) }, set: { enabled in
                                var next = draft.conditions
                                next.sources.removeAll { $0 == app.id }
                                next.excludedSources.removeAll { $0 == app.id }
                                if enabled {
                                    if excluding { next.excludedSources.append(app.id) }
                                    else { next.sources.append(app.id) }
                                }
                                draft.conditions = next
                            }))
                        }
                    }.toggleStyle(.checkbox)
                }.frame(height: min(230, CGFloat(apps.count * 26)))
            }.frame(width: 230, alignment: .leading).padding(12)
        }
    }

    var body: some View {
        let conflict = model.ruleConflict(for: draft.id)
        let candidate = SmartCollection(saving: draft)
        VStack(alignment: .leading, spacing: 16) {
            Label(L10n.tr("Умная коллекция"), systemImage: "folder.badge.gearshape")
                .font(.title3.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    // Reserve the advanced label width so the fields stay put on disclosure.
                    Text(L10n.tr("Название")).frame(minWidth: 125, alignment: .leading)
                    TextField(L10n.tr("Название"), text: $draft.name).focused($naming)
                }
                GridRow {
                    Text(L10n.tr("Поиск"))
                    TextField(L10n.tr("Поиск везде"), text: $draft.query)
                }
                GridRow {
                    Text(L10n.tr("Тип"))
                    Picker(L10n.tr("Тип"), selection: $draft.filter.type) { FilterTypes() }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                }
                GridRow {
                    Text(L10n.tr("Приложение"))
                    applicationMenu(excluding: false)
                }
                GridRow {
                    Text(L10n.tr("Скопировано"))
                    Picker(L10n.tr("Скопировано"), selection: $draft.filter.period) { FilterPeriods() }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { expanded.toggle() } label: {
                    Label {
                        Text(L10n.tr("Дополнительно"))
                    } icon: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain).accessibilityValue(expanded ? L10n.tr("Свернуть") : L10n.tr("Развернуть"))
                if expanded {
                    GridRow {
                        Text(L10n.tr("Фильтры"))
                        Picker(L10n.tr("Фильтры"), selection: $draft.conditions.any) {
                            Text(L10n.tr("Все условия")).tag(false)
                            Text(L10n.tr("Любое условие")).tag(true)
                        }.labelsHidden().pickerStyle(.menu)
                    }
                    GridRow {
                        Text(L10n.tr("Домены ссылок"))
                        TextField("example.org, example.net", text: $draft.conditions.domains)
                    }
                    GridRow {
                        Text(L10n.tr("Кроме доменов"))
                        TextField("ads.example.org", text: $draft.conditions.excludedDomains)
                    }
                    GridRow {
                        Text(L10n.tr("Кроме приложений"))
                        applicationMenu(excluding: true)
                    }
                }
            }.textFieldStyle(.roundedBorder).pickerStyle(.menu)
            if expanded && draft.smartFilter.valid {
                Text(L10n.tr("Домены через запятую, включая поддомены. Поиск и исключения действуют всегда."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !draft.smartFilter.valid {
                Text(L10n.tr("Проверьте домены и длину списка условий.")).font(.callout).foregroundStyle(.orange)
            }
            if let conflict {
                Text(conflict.message).font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !expanded {
                Text(L10n.tr("Новые совпадения со всех устройств появятся здесь автоматически."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.orange) }
            if conflict != nil { SmartMatchLabel(model: model, rule: draft) }
            HStack {
                if conflict == nil { SmartMatchLabel(model: model, rule: draft) }
                Spacer()
                if let conflict {
                    Button(conflict == .deleted ? L10n.tr("Принять удаление") : L10n.tr("Принять изменения")) {
                        dismiss()
                    }
                } else {
                    Button(L10n.tr("Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Button(conflict == nil ? L10n.tr("Сохранить") : L10n.tr("Сохранить копию")) {
                    do { try model.saveRule(draft, asCopy: conflict != nil); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
                    .disabled(!candidate.valid || (conflict != nil && candidate.name == model.editingRule?.normalizedName))
            }
            .onChange(of: conflict) { error = "" }
            .onChange(of: draft.name) { error = "" }
        }.frame(width: 380).padding(22).onAppear {
            naming = true
            let conditions = draft.conditions
            expanded = conditions.any || !conditions.domains.isEmpty || !conditions.excludedDomains.isEmpty ||
                !conditions.excludedSources.isEmpty
        }
    }
}

struct FilterTypes: View {
    var body: some View {
        Text(L10n.tr("Все типы")).tag(ContentFilter.all)
        Text(L10n.tr("Текст")).tag(ContentFilter.text)
        Text(L10n.tr("Изображения")).tag(ContentFilter.images)
        Text("PDF").tag(ContentFilter.files)
        Text(L10n.tr("Ссылки")).tag(ContentFilter.links)
        Text(L10n.tr("Код")).tag(ContentFilter.code)
    }
}
struct FilterPeriods: View {
    var body: some View {
        Text(L10n.tr("За всё время")).tag(TimeFilter.all)
        Text(L10n.tr("За сутки")).tag(TimeFilter.day)
        Text(L10n.tr("За неделю")).tag(TimeFilter.week)
        Text(L10n.tr("За месяц")).tag(TimeFilter.month)
    }
}

struct SmartDestinations: View {
    @ObservedObject var model: AppModel
    var compact = false

    var body: some View {
        ForEach(model.smartCollections) { rule in
            SidebarDestination(model: model, title: rule.name, icon: "folder.badge.gearshape", color: .teal,
                               count: nil, sectionID: rule.destination, acceptsDrop: false, iconsOnly: compact)
                .contextMenu {
                    Button(L10n.tr("Изменить условия…")) { model.editingRule = rule }
                    Button(L10n.tr("Удалить коллекцию…"), role: .destructive) {
                        let alert = NSAlert()
                        alert.messageText = L10n.tr("Удалить коллекцию «{0}»?", arguments: [rule.name])
                        alert.informativeText = L10n.tr("Карточки останутся в истории.")
                        alert.addButton(withTitle: L10n.tr("Отмена"))
                        alert.addButton(withTitle: L10n.tr("Удалить"))
                        if alert.runModal() == .alertSecondButtonReturn {
                            do { try model.removeRule(rule) } catch { model.error = error.localizedDescription }
                        }
                    }
                }
        }
    }
}

struct InboxDestination: View {
    @ObservedObject var model: AppModel
    var compact = false
    var body: some View {
        let count = model.inboxClips.count
        if count > 0 {
            SidebarDestination(model: model, title: L10n.tr("Входящие"), icon: "tray.and.arrow.down", color: .teal,
                               count: count, sectionID: AppModel.inbox, acceptsDrop: false, iconsOnly: compact)
                .contextMenu {
                    Button(L10n.tr("Убрать из входящих")) {
                        do { try model.clearInbox() } catch { model.error = error.localizedDescription }
                    }
                }
        }
    }
}
