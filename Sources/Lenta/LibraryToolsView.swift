import AppKit
import SwiftUI
import LentaCore

struct LibraryFilterButton: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Menu {
            Picker(L10n.tr("Тип"), selection: $model.filter.type) {
                FilterTypes()
            }
            Picker(L10n.tr("Приложение"), selection: $model.filter.source) {
                Text(L10n.tr("Все приложения")).tag("")
                ForEach(model.filterSources, id: \.id) { Text($0.name).tag($0.id) }
            }
            Picker(L10n.tr("Скопировано"), selection: $model.filter.period) {
                FilterPeriods()
            }
            Divider()
            if let rule = model.activeRule {
                Button(L10n.tr("Изменить условия…")) { model.editingRule = rule }
            } else if model.sectionSearch == nil && !model.searchAllWords {
                Button(L10n.tr("Сохранить как умную коллекцию…")) { model.beginSmartCollection() }
                    .disabled(!model.filter.active && !model.isGlobalSearch)
            }
            Button(L10n.tr("Сбросить фильтры")) { model.filter = ClipFilter() }.disabled(!model.filter.active)
            Button(L10n.tr("Выбрать все показанные")) { model.markAll() }.disabled(model.clips.isEmpty)
        } label: {
            Label(L10n.tr("Тип, приложение и время копирования"),
                  systemImage: model.filter.active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .labelStyle(.iconOnly)
                .font(.system(size: 16))
                .foregroundStyle(model.filter.active ? Color.accentColor : Color.secondary)
                .frame(width: 30, height: 30)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityIdentifier("lenta.toolbar.filters")
            .accessibilityLabel(L10n.tr("Тип, приложение и время копирования"))
            .help(L10n.tr("Тип, приложение и время копирования"))
    }
}
extension AppModel {
    var sequenceProgress: String {
        L10n.tr("Осталось {0} из {1}", arguments: [String(sequenceRemaining), String(sequenceTotal)])
    }
}

struct SelectionToolsView: View {
    @ObservedObject var model: AppModel
    var pasteSeparated: (([UUID], String) -> Void)? = nil
    @State private var launch: (queue: UUID, cards: [UUID])?

    private func selectionHint(_ ids: [UUID]) -> String {
        guard let queue = model.sequenceSelectionID, model.sequenceRemaining > 0 else {
            return L10n.tr("⌘V — вместе · перетаскивание — группой")
        }
        let key = model.shortcuts.binding(.queueNext).title
        if launch?.queue == queue, launch?.cards == ids, model.sequenceRemaining == model.sequenceTotal {
            return L10n.tr("Перейдите в нужное поле и нажмите {0}", arguments: [key])
        }
        return model.sequenceProgress + " · " + key
    }

    var body: some View {
        let cards = model.markedClips
        let ids = cards.map(\.id)
        HStack(spacing: 12) {
            Text(L10n.tr("Выбрано: {0}", arguments: [String(cards.count)])).monospacedDigit()
            Button(L10n.tr("Скопировать")) { _ = model.copyMarked(background: true) }
            Menu(L10n.tr("Действия")) {
                if cards.count > 1 {
                    Button(L10n.tr("Вставлять по одной")) {
                        guard ids == model.markedClips.map(\.id) else { return }
                        let previous = model.sequenceSelectionID
                        model.startMarkedSequence()
                        if let queue = model.sequenceSelectionID, queue != previous {
                            launch = (queue, ids)
                        }
                    }
                        .accessibilityIdentifier("lenta.selection.sequence")
                }
                if let pasteSeparated, cards.count > 1, cards.count <= 256,
                   cards.allSatisfy({ $0.content?.value.supportsPlainText == true }) {
                    Menu(L10n.tr("Вставить текст с разделителем")) {
                        Button(L10n.tr("Новая строка")) { pasteSeparated(ids, "\n") }
                        Button(L10n.tr("Запятая и пробел")) { pasteSeparated(ids, ", ") }
                        Button(L10n.tr("Пробел")) { pasteSeparated(ids, " ") }
                        Button(L10n.tr("Точка с запятой")) { pasteSeparated(ids, "; ") }
                        Button(L10n.tr("Свой разделитель…")) {
                            let alert = NSAlert()
                            alert.messageText = L10n.tr("Свой разделитель")
                            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
                            field.placeholderString = L10n.tr("Оставьте пустым, чтобы склеить текст")
                            alert.accessoryView = field
                            alert.window.initialFirstResponder = field
                            alert.addButton(withTitle: L10n.tr("Вставить"))
                            alert.addButton(withTitle: L10n.tr("Отмена"))
                            guard alert.runModal() == .alertFirstButtonReturn else { return }
                            guard field.stringValue.utf8.count <= 1024 else {
                                model.error = L10n.tr("Разделитель слишком длинный.")
                                return
                            }
                            pasteSeparated(ids, field.stringValue)
                        }
                        Button(L10n.tr("Табуляция")) { pasteSeparated(ids, "\t") }
                    }
                    Divider()
                }
                Button(L10n.tr("В избранное")) { model.requestChangeMarked(.favorite(true)) }
                Button(L10n.tr("Убрать из избранного")) { model.requestChangeMarked(.favorite(false)) }
                Menu(L10n.tr("В коллекцию")) {
                    ForEach(model.collections, id: \.self) { name in Button(name) { model.requestChangeMarked(.collection(name)) } }
                    Divider()
                    Button(L10n.tr("Убрать из коллекции")) { model.requestChangeMarked(.collection("")) }
                }
                Divider()
                Button(L10n.tr("Удалить выбранные…"), role: .destructive) {
                    let ids = model.markedClips.map(\.id)
                    guard !ids.isEmpty else { return }
                    let count = ids.count
                    let alert = NSAlert(); alert.messageText = L10n.tr("Удалить {0} записей со всех устройств?", arguments: [String(describing: count)])
                    alert.informativeText = model.deleteExplanation
                    alert.addButton(withTitle: L10n.tr("Отмена")); alert.addButton(withTitle: L10n.tr("Удалить"))
                    if alert.runModal() == .alertSecondButtonReturn { model.requestChangeMarked(.delete, confirmedIDs: ids) }
                }
            }.fixedSize()
            Spacer()
            Text(selectionHint(ids))
                .onChange(of: ids) { launch = nil }
                .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            Button { model.marked = [] } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel(L10n.tr("Снять выделение")).help(L10n.tr("Снять выделение"))
        }.font(.system(size: 11)).controlSize(.small).padding(.horizontal, 20).padding(.vertical, 5)
    }
}
