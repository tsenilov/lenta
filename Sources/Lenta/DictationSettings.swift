import AppKit
import LentaCore
import SwiftUI

@MainActor struct DictationSettings: View {
    @ObservedObject private var speech = DictationController.shared
    private let help = L10n.tr("Клавиша микрофона запускает диктовку Ленты. Повторное нажатие этой клавиши или нажатие Esc завершает диктовку с сохранением результата. Вставленный текст попадает в историю, если запись разрешена.")

    static func name(_ code: String) -> String {
        let locale = Locale(identifier: L10n.language.rawValue)
        let base = String(code.prefix { $0 != "-" && $0 != "_" })
        let name = locale.localizedString(forLanguageCode: base) ?? base
        guard base != code else { return name }
        let variant = String(code.dropFirst(base.count + 1))
        if variant.count == 2, let region = locale.localizedString(forRegionCode: variant) {
            return name + " · " + region
        }
        let script = variant.prefix(1).uppercased() + variant.dropFirst().lowercased()
        return name + " · " + (script.count == 4 ? locale.localizedString(forScriptCode: script) ?? variant : variant)
    }

    private static let choices = DictationModels.languages.map { ($0, name($0)) }
        .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }

    private func choice<Control: View>(_ title: String, value: String, @ViewBuilder control: () -> Control) -> some View {
        // Leave room for the native menu arrows. A language variant can be
        // the only difference between two choices, so keep its suffix visible.
        let width = max(156, ceil((value as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width) + 42)
        let picker = control().labelsHidden().disabled(speech.busy).help(value)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(title).fixedSize()
                Spacer(minLength: 0)
                picker.frame(width: width)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fixedSize(horizontal: false, vertical: true)
                picker.frame(maxWidth: .infinity)
            }
        }
        .settingsRow(title)
    }

    var body: some View {
        SettingsCard(L10n.tr("Диктовка"), icon: "mic", help: help) {
            SettingsSwitch(title: L10n.tr("Распознавать речь на этом Mac"),
                           isOn: Binding(get: { speech.enabled }, set: speech.setEnabled), hint: help)
                .disabled(speech.busy && !speech.enabled)
            choice(L10n.tr("Язык диктовки"), value: Self.name(speech.language)) {
                Picker(L10n.tr("Язык диктовки"), selection: Binding(get: { speech.language }, set: speech.selectLanguage)) {
                    ForEach(Self.choices, id: \.0) { item in Text(item.1).tag(item.0) }
                }
            }
            let shortcut = L10n.tr("Микрофон") + " · ⌃⌥D"
            let functionKey = L10n.tr("Микрофон") + " · F5"
            choice(L10n.tr("Клавиши диктовки"), value: speech.useF5 ? functionKey : shortcut) {
                Picker(L10n.tr("Клавиши диктовки"), selection: Binding(get: { speech.useF5 }, set: speech.setUseF5)) {
                    Text(shortcut).tag(false)
                    Text(functionKey).tag(true)
                }
            }
            if !speech.status.isEmpty {
                Text(speech.status).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else if speech.keyUnavailable {
                Text(L10n.tr("Клавиша микрофона недоступна. Используйте {0}.", arguments: [speech.useF5 ? "F5" : "⌃⌥D"]))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
