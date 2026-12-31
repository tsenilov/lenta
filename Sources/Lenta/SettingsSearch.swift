import Foundation
import LentaCore
import SwiftUI

/// The index contains only built-in labels. It never reads accounts, device
/// names, clipboard entries, diagnostics or values entered into controls.
struct SettingsDestination: Identifiable, Equatable {
    let page: PreferencesView.Page
    let heading: String
    let label: String
    var row: String?
    var reason: String?
    var storageSection: StorageManagementView.Section? {
        guard page == .data else { return nil }
        if row == L10n.tr("Корзина") { return .trash }
        if row == L10n.tr("Найти дубликаты") { return .duplicates }
        return nil
    }
    var id: String { page.rawValue + "/" + heading + "/" + (row ?? "") }

    struct Row: Hashable {
        let heading: String
        let label: String
    }
    var rowID: Row? { row.map { Row(heading: heading, label: $0) } }

    // Keep the search result compact when the group repeats the page name.
    var context: String {
        if let reason, reason != label { return reason }
        let section = L10n.tr(page.rawValue)
        if label == section { return heading == section ? "" : heading }
        return heading == section || label == heading ? section : section + " · " + heading
    }

    // Account state can add, remove or replace results while the user is
    // navigating them. Return should follow the highlighted setting.
    static func selectionIndex(in results: [Self], id: ID?) -> Int? {
        results.firstIndex { $0.id == id } ?? results.indices.first
    }

    struct Jump: Equatable {
        let target: SettingsDestination
        let request = UUID()
    }

    // A synonym identifies a built-in control, even if the group also matches.
    private static let rowAliases: [String: [String]] = [
        "Запускать Lenta при входе в систему": ["автозапуск", "автозагрузка", "запуск при включении", L10n.tr("запуск при включении"), "login", "startup", "launch"],
        "Записывать историю": ["история", "запись", "пауза", "pause", "recording"],
        "Сохранять повторные копии отдельно": ["повторы", "сохранять дубликаты", "keep duplicates"],
        "Показывать историю по новизне": [
            "Вернуть мою сортировку", L10n.tr("Вернуть мою сортировку"), "Show newest history first", "Restore my ordering"
        ],
        "Найти дубликаты": ["дубликаты", L10n.tr("Дубликаты"), "duplicates", "найти повторы"],
        "Сбросить разрешение только Lenta": ["сброс"],
        "По умолчанию": ["сброс прокрутки"],
        "Показывать левое меню": ["sidebar", "боковая панель"],
        "Открывать панель из угла экрана": ["активный угол", "горячий угол", L10n.tr("горячий угол"), "hot corner"]
            + HotCorner.allCases.filter { $0 != .off }.map(\.title),
        "Задержка": ["задержка угла", "задержка панели", "corner delay"]
            + HotCorner.delays.map { L10n.tr("{0} мс", arguments: [String($0)]) },
        "Только с клавишей ⌥": ["option", "alt", "⌥"],
        "Тема": ["оформление", "цвет", "theme"],
        "Язык интерфейса": ["language"],
        "Распознавать речь на этом Mac": ["голосовой ввод", "распознавание речи", "voice typing", "speech recognition"],
        "Язык диктовки": ["язык распознавания", "dictation language"],
        "Клавиши диктовки": [L10n.tr("Микрофон"), "микрофон", "microphone", "F5", "⌃⌥D", "ctrl option d"],
        "Синхронизировать настройки": [L10n.tr("Общие настройки на всех Mac"), "Общие настройки на всех Mac", "синхронизация настроек", "shared settings"],
        "Синхронизировать сейчас": ["Повторить", L10n.tr("Повторить"), "retry"],
        "Выйти из Google": ["выход", "выход из Google", "выход из аккаунта", "отключить Google", "выйти из аккаунта", "sign out", "disconnect google", L10n.tr("Отключить") + " Google"],
        "Код группы": ["group code"],
        "Создать защищённую группу": ["create group"],
        "Подключиться к группе": ["join group"],
        "Пропускать ключи и токены известных форматов": ["защита", "безопасность", "защита истории", "секреты", "secrets", "pem"],
        "Ввести идентификаторы вручную": ["bundle id", "идентификатор приложения", L10n.tr("Ввести ID…")],
        "Находить текст внутри изображений": ["ocr", "распознавание", "фото", "screenshot"],
        "Показывать историю в Spotlight": ["спотлайт", "системный поиск", "spotlight"],
        "Область индексации": ["индексация", "indexing"],
        "Реверс колеса мыши": ["инверсия", "направление", "reverse"],
        "Скорость колеса": ["speed", "скорость мыши", L10n.tr("скорость мыши"), "mouse speed"],
        "Плавная прокрутка колесом": ["smooth"],
        "Хранить историю": ["история", "хранение истории", "срок хранения", "автоочистка", "сколько хранить", L10n.tr("сколько хранить"), "retention"],
        "Место на диске и корзина…": ["storage"],
        "Корзина": ["корзину", "удалённые карточки", "trash"],
        "Создать копию": [L10n.tr("Создать копию") + "…", "Полная резервная копия", L10n.tr("Полная резервная копия")],
        "Выгрузить в файл…": ["экспорт", "export"],
        "Восстановить из файла…": ["импорт", "восстановление", "import", "restore"],
        "Проверять автоматически": ["автопроверка"],
        ShortcutAction.queueNext.titleKey: [
            "Начать с последней карточки", "Start with the Last Card", L10n.tr("Начать с последней карточки"),
            "Вставлять по одной", L10n.tr("Вставлять по одной"), "очередь", "queue"
        ]
    ]

    private struct Group {
        let page: PreferencesView.Page
        let heading: String
        let labels: [(key: String, title: String, terms: [String])]
        let titles: [String]
        let words: String
        let groupQueries: [String]

        init(_ page: PreferencesView.Page, _ title: String, _ labels: [String], _ aliases: String = "",
             groupQueries: [String] = []) {
            self.page = page
            self.groupQueries = groupQueries
            heading = L10n.tr(title)
            self.labels = labels.map { key in
                let title = L10n.tr(key)
                return (key, title, [key, title] + (rowAliases[key] ?? []))
            }
            titles = [heading, title, page.rawValue, L10n.tr(page.rawValue)]
            let searchable = self.labels.flatMap { $0.terms }
            words = (titles + [aliases] + searchable + groupQueries)
                .joined(separator: " ").lowercased()
        }
    }

    private static let groups: [Group] = [
        Group(.general, "Запуск и запись", ["Запускать Lenta при входе в систему",
            "Сохранять повторные копии отдельно"]),
        Group(.general, "Автовставка", ["Разрешить автовставку…", "Проверить доступ", "Открыть разрешения macOS",
            "Диагностика доступа", "Копировать диагностику", "Показать Lenta в Finder"] +
            (PastePermission.usesScopedAccess ? ["Разрешить для всех приложений…", "Выбрать приложение…"] : ["Сбросить разрешение только Lenta"]),
            "универсальный доступ разрешения accessibility permissions paste"),
        Group(.general, "Вид панели", ["Показывать левое меню", "Высота панели", "Размер по умолчанию",
            "Открывать панель из угла экрана", "Задержка", "Только с клавишей ⌥"]),
        Group(.general, "Внешний вид", ["Тема", "Язык интерфейса"]),
        Group(.general, "История", ["Показывать историю по новизне"]),
        Group(.sync, "Google Drive", ["Войти через Google", "Синхронизировать сейчас", "Переподключить Google Drive…",
            "Выйти из Google", "Доверять этой папке", "Подключиться снова"],
            ["Код этого Mac", "Разрешить доступ к истории"].map { $0 + " " + L10n.tr($0) }.joined(separator: " ")
                + " аккаунт обмен account login", groupQueries: ["облако", "cloud", L10n.tr("облако")]),
        Group(.sync, "Устройства Ленты", [], "устройства отключить mac последний обмен devices disconnect " + L10n.tr("Отключить") + " " + L10n.tr("Последний обмен: ")),
        Group(.sync, "Защищённая синхронизация", ["Код группы", "Создать защищённую группу", "Подключиться к группе",
            "Включить защиту…", "Пригласить Mac", "Найти приглашение", "Завершить подключение", "Включить простой вход…",
            "Перейти на обычную синхронизацию…"],
            ["Подключение новых Mac", "Отозвать доступ", "Предложить сопряжение", "Код совпадает"].map { $0 + " " + L10n.tr($0) }.joined(separator: " ")
                + " защита безопасность шифрование сопряжение protected sync encryption pairing revoke"),
        Group(.sync, "Настройки", ["Синхронизировать настройки"]),
        Group(.sync, "Имя этого Mac", ["Сохранить имя Mac"], "название компьютера device name"),
        Group(.sync, "Папка Google Drive", ["Синхронизировать конкретную папку…", "Подключить с выбором папки…"], "folder"),
        Group(.privacy, "Запись истории", ["Записывать историю", "Пропускать ключи и токены известных форматов"]),
        Group(.privacy, "Исключённые приложения", ["Добавить приложение…", "Ввести идентификаторы вручную"],
            "исключения пароли exclusions passwords",
            groupQueries: ["не копировать из приложения", "ignore app", L10n.tr("не копировать из приложения")]),
        Group(.privacy, "Поиск по фотографиям", ["Находить текст внутри изображений", "Удалить распознанный индекс"],
            "картинок"),
        Group(.privacy, "Поиск Spotlight", ["Показывать историю в Spotlight", "Область индексации", "Этот Mac", "Избранное", "Все устройства"],
            "индекс system search index"),
        Group(.mouse, "Прокрутка", ["Управление прокруткой мыши"] + (PastePermission.usesScopedAccess
            ? ["Разрешить для всех приложений…", "Выбрать приложение…"] : ["Открыть Универсальный доступ…"]), "scroll"),
        Group(.mouse, "Параметры колеса", ["Профиль прокрутки", "Точный", "Сбалансированный", "Плавный", "Быстрый",
            "Реверс колеса мыши", "Плавная прокрутка колесом", "Скорость колеса",
            "Минимальный шаг колеса", "Плавность колеса", "По умолчанию"], "wheel"),
        Group(.mouse, "Профили приложений", ["Добавить профиль приложения…"], "приложения app profiles"),
        Group(.mouse, "Исключения для мыши", ["Добавить приложение…", "Ввести идентификаторы вручную"], "приложения exclusions"),
        Group(.keyboard, "В любом приложении", ShortcutAction.allCases.filter { $0.global }.map(\.titleKey),
              "горячие клавиши сочетания shortcuts hotkeys"),
        Group(.keyboard, "Диктовка", ["Распознавать речь на этом Mac", "Язык диктовки", "Клавиши диктовки"],
              "голос речь диктовать voice dictation"),
        Group(.keyboard, "В открытой ленте", ShortcutAction.allCases.filter { !$0.global }.map(\.titleKey),
              "горячие клавиши сочетания слоты поиск и просмотр вставка shortcuts hotkeys"),
        Group(.data, "Хранение на этом Mac", ["Хранить историю", "Лимит обычной истории", "Без лимита", "Бессрочно", "Сутки", "Неделю", "Месяц",
            "Три месяца", "Год", "Обычные записи", "Очистить историю сейчас", "Управление диском", "Место на диске и корзина…",
            "Корзина", "Найти дубликаты"], "лимит удаление"),
        Group(.data, "Архив истории", ["Каждый день на Google Drive", "Полная резервная копия", "Объединить с копией", "Восстановить из файла…",
            "Забыть сохранённый пароль копий", "Создать копию", "Копии на Google Drive…"], "экспорт импорт восстановление backup restore"),
        Group(.data, "Только настройки", ["Каждый день на Google Drive", "Создать копию сейчас", "Копии на Google Drive…",
            "Выгрузить в файл…", "Восстановить из файла…"], "резервная копия экспорт импорт backup restore"),
        Group(.data, "Хранилище устройств", [], "устройства скрыть devices " + L10n.tr("Скрыть из бокового меню") + " " + L10n.tr("Вернуть в боковое меню")),
        Group(.updates, "Обновления", ["Проверять автоматически", "Проверить обновления"], "версия updates version")
    ]

    // Picker values and accessibility descriptions lead to the owning control.
    private static let controls = [
        "Точный": "Профиль прокрутки", "Сбалансированный": "Профиль прокрутки",
        "Плавный": "Профиль прокрутки", "Быстрый": "Профиль прокрутки",
        "Диагностика доступа": "Проверить доступ",
        "Этот Mac": "Область индексации", "Избранное": "Область индексации",
        "Все устройства": "Область индексации",
        "Бессрочно": "Хранить историю", "Сутки": "Хранить историю", "Неделю": "Хранить историю",
        "Месяц": "Хранить историю", "Три месяца": "Хранить историю", "Год": "Хранить историю",
        "Без лимита": "Лимит обычной истории", "Очистить историю сейчас": "Обычные записи",
        "Место на диске и корзина…": "Управление диском", "Полная резервная копия": "Создать копию",
        "Объединить с копией": "Восстановить из файла…"
    ]

    /// One search field owns this single entry. Dynamic account actions
    /// are resolved afterwards on every render, including arrow navigation.
    final class Search {
        private var last: (query: String, manualOrder: Bool, matches: [SettingsDestination])?

        func results(_ query: String, manualOrder: Bool) -> [SettingsDestination] {
            if query.isEmpty {
                last = nil
                return []
            }
            if let last, last.manualOrder == manualOrder, last.query == query {
                return last.matches
            }
            let matches = SettingsDestination.results(query, manualOrder: manualOrder)
            // Do not retain oversized pasted input or unsuccessful searches.
            last = !matches.isEmpty && query.utf8.count <= 256 ? (query, manualOrder, matches) : nil
            return matches
        }
    }

    static func results(_ query: String, manualOrder: Bool = true) -> [Self] {
        // A pasted document is not a settings query. Bound tokenization and
        // repeated locale-aware comparisons on the UI thread.
        guard query.utf8.count <= 1024 else { return [] }
        let term = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !term.isEmpty else { return [] }
        func find(_ text: String) -> [Self] {
            let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
            var hits: [Self] = []
            var preferred: [Self] = []
            for group in groups {
                #if !LENTA_DICTATION
                if group.heading == L10n.tr("Диктовка") { continue }
                #endif
                guard manualOrder || group.page != .general || group.heading != L10n.tr("История"),
                      tokens.allSatisfy({ group.words.localizedStandardContains($0) }) else { continue }
                // A whole group synonym outranks incidental matches in unrelated rows.
                if group.groupQueries.contains(where: { $0.localizedCaseInsensitiveCompare(text) == .orderedSame }) {
                    preferred.append(Self(page: group.page, heading: group.heading, label: group.heading))
                    continue
                }
                var matches = group.labels.filter { entry in
                    entry.terms.contains { $0.localizedStandardContains(text) }
                }
                let exact = matches.filter { entry in
                    entry.terms.contains { $0.localizedCaseInsensitiveCompare(text) == .orderedSame }
                }
                if matches.isEmpty && tokens.count > 1 {
                    // A page or heading can qualify a row, e.g. “мышь bundle id”.
                    let terms = tokens.filter { token in
                        !group.titles.contains { $0.localizedStandardContains(token) }
                    }
                    if !terms.isEmpty {
                        matches = group.labels.filter { entry in
                            terms.allSatisfy { token in entry.terms.contains { $0.localizedStandardContains(token) } }
                        }
                    }
                }
                let broad = group.titles.contains { $0.localizedStandardContains(text) } ||
                            (tokens.count == 1 && matches.count > 1)
                var seen = Set<String>()
                if !exact.isEmpty || !broad {
                    for match in (exact.isEmpty ? matches : exact) {
                        let row = L10n.tr(controls[match.key] ?? match.key)
                        guard seen.insert(row).inserted else { continue }
                        let label = ["Диагностика доступа", "Полная резервная копия", "Объединить с копией"].contains(match.key)
                            ? row : match.title
                        let hit = Self(page: group.page, heading: group.heading, label: label, row: row)
                        if !exact.isEmpty && hit.storageSection != nil { preferred.append(hit) }
                        else { hits.append(hit) }
                    }
                }
                if seen.isEmpty {
                    hits.append(Self(page: group.page, heading: group.heading, label: group.heading))
                }
            }
            return preferred + hits.sorted { left, right in
                if (left.row != nil) != (right.row != nil) { return left.row != nil }
                return left.label.localizedStandardContains(text) && !right.label.localizedStandardContains(text)
            }
        }
        let exact = find(term)
        guard exact.isEmpty, let alternative = SearchLayout.alternative(for: term) else { return exact }
        return find(alternative)
    }
}

private struct SettingsHighlightKey: EnvironmentKey {
    static let defaultValue: SettingsDestination? = nil
}
extension EnvironmentValues {
    var settingsHighlight: SettingsDestination? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

struct SettingsFindField: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let manualOrder: Bool
    @ObservedObject var permission: PastePermission
    let resolve: (SettingsDestination) -> SettingsDestination?
    let icon: (PreferencesView.Page) -> String
    let reveal: (SettingsDestination) -> Void
    @State private var search = SettingsDestination.Search()
    @State private var selectedID: SettingsDestination.ID?
    @Environment(\.settingsTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let style = ThemeAppearance(theme: theme, scheme: scheme, contrast: contrast)
        let field = RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
        var seen = Set<String>()
        let results = search.results(query, manualOrder: manualOrder)
            .compactMap(resolve).filter { seen.insert($0.id).inserted }
        let cursor = SettingsDestination.selectionIndex(in: results, id: selectedID)
        HStack(spacing: 3) {
            Button { focused.wrappedValue = true } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(L10n.tr("Поиск по настройкам"))
            .help(L10n.tr("Поиск по настройкам") + " (⌘F)")
            TextField(L10n.tr("Поиск"), text: $query)
                .textFieldStyle(.plain).focused(focused).autocorrectionDisabled().privacySensitive()
                .accessibilityLabel(L10n.tr("Поиск по настройкам"))
                .accessibilityIdentifier("lenta.settings.search")
                .onChange(of: query) { selectedID = nil }
                // Refresh on entry and return from System Settings, never per keystroke.
                .onChange(of: query.isEmpty, initial: true) {
                    if !query.isEmpty { permission.refresh() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if !query.isEmpty { permission.refresh() }
                }
                .onSubmit {
                    // AppKit may keep the submit handler from before the last arrow event.
                    // Read the live selection instead of its render-time offset.
                    if let index = SettingsDestination.selectionIndex(in: results, id: selectedID) {
                        reveal(results[index])
                    }
                }
                .onExitCommand { query = ""; focused.wrappedValue = false }
                .onKeyPress(.downArrow) {
                    guard let cursor = SettingsDestination.selectionIndex(in: results, id: selectedID) else { return .ignored }
                    selectedID = results[min(results.count - 1, cursor + 1)].id
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    guard let cursor = SettingsDestination.selectionIndex(in: results, id: selectedID) else { return .ignored }
                    selectedID = results[max(0, cursor - 1)].id
                    return .handled
                }
            if !query.isEmpty {
                Button { query = ""; focused.wrappedValue = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 20, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(L10n.tr("Очистить поиск"))
            }
        }
        .font(theme.typeface(12, weight: .regular))
        .padding(.leading, 7).padding(.trailing, 4).frame(height: 30)
        .background(Color.primary.opacity(0.055), in: field)
        .overlay(field.strokeBorder(focused.wrappedValue ? style.accent : (style.increased ? style.border : Color.primary.opacity(0.10)),
                                    lineWidth: focused.wrappedValue ? 1.5 : 1).allowsHitTesting(false))
        .padding(.bottom, 8)
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if results.isEmpty {
                            Text(L10n.tr("Ничего не найдено")).foregroundStyle(.secondary)
                                .font(.callout).padding(8)
                        }
                        ForEach(Array(results.enumerated()), id: \.element.id) { offset, item in
                            Button { reveal(item) } label: {
                                SettingsSidebarLabel(icon: icon(item.page), title: item.label,
                                                     detail: item.context, selected: offset == cursor)
                            }
                            .buttonStyle(.plain).id(offset)
                            .accessibilityAddTraits(cursor == offset ? .isSelected : [])
                        }
                    }
                }
                .onChange(of: cursor) { if let cursor { reader.scrollTo(cursor) } }
                .onChange(of: query) { reader.scrollTo(0, anchor: .top) }
            }
        }
    }
}
