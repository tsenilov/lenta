import Foundation
import LentaCore
import SwiftUI

@MainActor struct DictationSettings: View {
    @ObservedObject private var speech = DictationController.shared
    private let help = L10n.tr("Клавиша микрофона запускает и завершает диктовку Ленты. Esc отменяет запись. Вставленный текст попадает в историю, если запись разрешена.")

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

    private func choice<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            control().labelsHidden().frame(width: 150).disabled(speech.busy)
        }
        .settingsRow(title)
    }

    var body: some View {
        SettingsCard(L10n.tr("Диктовка"), icon: "mic", help: help) {
            SettingsSwitch(title: L10n.tr("Распознавать речь на этом Mac"),
                           isOn: Binding(get: { speech.enabled }, set: speech.setEnabled), hint: help)
                .disabled(speech.busy && !speech.enabled)
            choice(L10n.tr("Язык диктовки")) {
                Picker(L10n.tr("Язык диктовки"), selection: Binding(get: { speech.language }, set: speech.selectLanguage)) {
                    ForEach(Self.choices, id: \.0) { item in Text(item.1).tag(item.0) }
                }
            }
            choice(L10n.tr("Клавиши диктовки")) {
                Picker(L10n.tr("Клавиши диктовки"), selection: Binding(get: { speech.useF5 }, set: speech.setUseF5)) {
                    Text(L10n.tr("Микрофон") + " · ⌃⌥D").tag(false)
                    Text(L10n.tr("Микрофон") + " · F5").tag(true)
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
