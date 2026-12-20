import Foundation
import LentaCore
import SwiftUI

/// The index contains only built-in labels. It never reads accounts, device
/// names, clipboard entries, diagnostics or values entered into controls.
struct SettingsDestination: Identifiable, Equatable {
    let page: PreferencesView.Page
    let heading: String
    let label: String
    var id: String { page.rawValue + "/" + heading }

    struct Jump: Equatable {
        let target: SettingsDestination
        let request = UUID()
    }

    private struct Group {
        let page: PreferencesView.Page
        let heading: String
        let labels: [String]
        let words: String

        init(_ page: PreferencesView.Page, _ title: String, _ labels: [String], _ aliases: String = "") {
            self.page = page
            heading = L10n.tr(title)
            self.labels = labels.map { L10n.tr($0) }
            words = ([heading, L10n.tr(page.rawValue), aliases, title] + self.labels + labels)
                .joined(separator: " ").lowercased()
        }
    }

    private static let groups: [Group] = [
        Group(.general, "Запуск и запись", ["Запускать Lenta при входе в систему", "Записывать историю",
            "Сохранять повторные копии отдельно"], "автозапуск автозагрузка дубликаты login startup launch duplicates"),
        Group(.general, "Автовставка", ["Разрешить автовставку…", "Проверить доступ", "Открыть разрешения macOS",
            "Диагностика доступа", "Копировать диагностику", "Показать Lenta в Finder", "Сбросить разрешение только Lenta"],
            "универсальный доступ разрешения accessibility permissions paste"),
        Group(.general, "Вид панели", ["Показывать левое меню", "Высота панели", "Размер по умолчанию",
            "Открывать панель из угла экрана", "Задержка", "Только с клавишей ⌥"], "активный угол hot corner sidebar"),
        Group(.general, "Внешний вид", ["Тема", "Язык интерфейса"], "оформление цвет language theme"),
        Group(.general, "История", ["Показывать историю по новизне", "Вернуть мою сортировку"]),
        Group(.sync, "Google Drive", ["Войти через Google", "Синхронизировать сейчас", "Переподключить Google Drive…",
            "Отключить", "Доверять этой папке"], "аккаунт облако обмен account cloud login"),
        Group(.sync, "Для этого Mac", ["Общие настройки на всех Mac"], "синхронизация настроек shared settings"),
        Group(.sync, "Имя этого Mac", ["Сохранить имя Mac"], "название компьютера device name"),
        Group(.sync, "Папка Google Drive", ["Синхронизировать конкретную папку…", "Подключить с выбором папки…"], "folder"),
        Group(.sync, "Хранилище устройств", [], "устройства скрыть devices"),
        Group(.privacy, "Запись истории", ["Записывать историю"], "пауза pause recording"),
        Group(.privacy, "Исключённые приложения", [], "исключения пароли exclusions passwords"),
        Group(.privacy, "Поиск по фотографиям", ["Находить текст внутри изображений", "Удалить распознанный индекс"],
            "ocr распознавание картинок фото screenshot"),
        Group(.mouse, "Прокрутка", ["Управление прокруткой мыши", "Открыть Универсальный доступ…"], "scroll"),
        Group(.mouse, "Параметры колеса", ["Реверс колеса мыши", "Плавная прокрутка колесом", "Скорость колеса",
            "Минимальный шаг колеса", "Плавность колеса", "По умолчанию"], "инверсия направление wheel smooth speed"),
        Group(.mouse, "Исключения для мыши", [], "приложения exclusions"),
        Group(.keyboard, "В любом приложении", ShortcutAction.allCases.filter { $0.global }.map(\.title),
              "горячие клавиши сочетания shortcuts hotkeys"),
        Group(.keyboard, "В открытой ленте", ShortcutAction.allCases.filter { !$0.global }.map(\.title),
              "горячие клавиши сочетания слоты поиск и просмотр вставка shortcuts hotkeys"),
        Group(.data, "Хранение на этом Mac", ["Хранить историю", "Лимит обычной истории", "Без лимита", "Бессрочно", "Сутки", "Неделю", "Месяц",
            "Три месяца", "Год", "Обычные записи", "Очистить историю сейчас", "Управление диском", "Место на диске и корзина…", "Дубликаты"],
            "срок хранения автоочистка корзина лимит удаление retention trash storage duplicates"),
        Group(.data, "Архив истории", ["Каждый день на Google Drive", "Полная резервная копия", "Объединить с копией",
            "Забыть сохранённый пароль копий", "Создать копию", "Копии на Google Drive…"], "экспорт импорт восстановление backup restore"),
        Group(.data, "Только настройки", ["Каждый день на Google Drive", "Создать копию сейчас", "Копии на Google Drive…",
            "Выгрузить в файл…", "Восстановить из файла…"], "резервная копия экспорт импорт backup restore"),
        Group(.updates, "Обновления", ["Проверять автоматически", "Проверить обновления"], "версия автопроверка updates version")
    ]

    static func results(_ query: String, manualOrder: Bool = true) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        func find(_ text: String) -> [Self] {
            let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
            let hits: [Self] = groups.compactMap { group in
                guard manualOrder || group.page != .general || group.heading != L10n.tr("История"),
                      tokens.allSatisfy({ group.words.localizedStandardContains($0) }) else { return nil }
                let match = group.labels.first { $0.localizedStandardContains(text) }
                // The diagnosis itself is generated only when the user runs the check.
                let label = match == L10n.tr("Диагностика доступа") ? L10n.tr("Проверить доступ") : match
                return Self(page: group.page, heading: group.heading, label: label ?? group.heading)
            }
            // Prefer a visible setting over a synonym on a different page.
            return hits.sorted { left, right in
                left.label.localizedStandardContains(text) && !right.label.localizedStandardContains(text)
            }
        }
        let exact = find(term)
        guard exact.isEmpty, let alternative = SearchLayout.alternative(for: term) else { return exact }
        return find(alternative)
    }
}

private struct SettingsHighlightKey: EnvironmentKey {
    static let defaultValue: String? = nil
}
extension EnvironmentValues {
    var settingsHighlight: String? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

struct SettingsFindField: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let manualOrder: Bool
    let icon: (PreferencesView.Page) -> String
    let reveal: (SettingsDestination) -> Void
    @State private var cursor = 0
    @Environment(\.settingsTheme) private var theme

    var body: some View {
        let results = SettingsDestination.results(query, manualOrder: manualOrder)
        HStack(spacing: 5) {
            Button { focused.wrappedValue = true } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(L10n.tr("Поиск по настройкам"))
            TextField(L10n.tr("Поиск"), text: $query)
                .textFieldStyle(.plain).focused(focused).autocorrectionDisabled().privacySensitive()
                .accessibilityLabel(L10n.tr("Поиск по настройкам"))
                .accessibilityIdentifier("lenta.settings.search")
                .onChange(of: query) { cursor = 0 }
                .onSubmit { if results.indices.contains(cursor) { reveal(results[cursor]) } }
                .onExitCommand { query = ""; focused.wrappedValue = false }
                .onKeyPress(.downArrow) {
                    guard !results.isEmpty else { return .ignored }
                    cursor = min(results.count - 1, cursor + 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    guard !results.isEmpty else { return .ignored }
                    cursor = max(0, cursor - 1)
                    return .handled
                }
            if !query.isEmpty {
                Button { query = ""; focused.wrappedValue = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel(L10n.tr("Очистить поиск"))
            }
        }
        .font(theme.typeface(13, weight: .regular))
        .padding(.horizontal, 8).frame(height: 30)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused.wrappedValue ? Color.accentColor : Color.clear))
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
                                HStack(alignment: .top, spacing: 7) {
                                    Image(systemName: icon(item.page)).frame(width: 16).foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.label).font(.callout).fixedSize(horizontal: false, vertical: true)
                                        Text(item.label == item.heading
                                             ? L10n.tr(item.page.rawValue)
                                             : L10n.tr(item.page.rawValue) + " · " + item.heading)
                                            .font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                .background(offset == cursor ? Color.accentColor.opacity(0.15) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: theme.controlRadius))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(offset)
                            .accessibilityAddTraits(cursor == offset ? .isSelected : [])
                        }
                    }
                }
                .onChange(of: cursor) { reader.scrollTo(cursor) }
                .onChange(of: query) { reader.scrollTo(0, anchor: .top) }
            }
        }
    }
}
