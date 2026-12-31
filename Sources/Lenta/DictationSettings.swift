import AppKit
import LentaCore
import SwiftUI

@MainActor struct DictationSettings: View {
    @ObservedObject private var speech = DictationController.shared
    private let help = L10n.tr("Нажмите клавишу микрофона для начала диктовки. Нажмите ещё раз или Esc, чтобы вставить текст. Результат сохраняется в истории, если запись разрешена.")

    static func name(_ code: String) -> String {
        let locale = L10n.locale
        let base = String(code.prefix { $0 != "-" && $0 != "_" })
        let localized = locale.localizedString(forLanguageCode: base) ?? base
        let name = String(localized.prefix(1)).uppercased(with: locale) + localized.dropFirst()
        guard base != code else { return name }
        // The recognizer uses a compound variant that isn't a locale identifier.
        if code == "uz-Latin-Russian" {
            let latin = locale.localizedString(forScriptCode: "Latn") ?? "Latn"
            let russian = locale.localizedString(forLanguageCode: "ru") ?? "ru"
            return name + " · " + latin + " + " + russian
        }
        let variant = String(code.dropFirst(base.count + 1))
        if variant.count == 2, let region = locale.localizedString(forRegionCode: variant) {
            return name + " · " + region
        }
        let script = variant.prefix(1).uppercased() + variant.dropFirst().lowercased()
        return name + " · " + (script.count == 4 ? locale.localizedString(forScriptCode: script) ?? variant : variant)
    }

    private static let choices = DictationModels.languages.map { ($0, name($0)) }
        .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }

    private static func menuWidth(_ value: String) -> CGFloat {
        // Leave room for the native menu arrows. A language variant can be
        // the only difference between two choices, so keep its suffix visible.
        max(156, ceil((value as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width) + 42)
    }

    private func choice<Control: View>(_ title: String, value: String, width: CGFloat,
                                       @ViewBuilder control: () -> Control) -> some View {
        let picker = control().labelsHidden().accessibilityLabel(title).disabled(speech.busy).help(value)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(title).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
                    .frame(minWidth: 86, idealWidth: 92, maxWidth: .infinity, alignment: .leading)
                picker.frame(width: width, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
                picker.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .settingsRow(title)
    }

    static func keyLabel(_ alternative: String, available: Bool) -> String {
        guard available else { return alternative }
        return [L10n.tr("Микрофон"), alternative].formatted(.list(type: .or).locale(L10n.locale))
    }

    static func explanation(_ failure: DictationKeyFailure) -> String {
        switch failure {
        case .unavailable: return L10n.tr("Не найдена клавиатура с поддержкой клавиши микрофона.")
        case .conflict: return L10n.tr("Клавиша микрофона или F5 уже переназначена.")
        case .rejected: return L10n.tr("macOS не применила переназначение клавиши микрофона.")
        case .helper: return L10n.tr("Не удалось запустить помощник клавиатуры.")
        case .shortcut: return L10n.tr("{0} занято другим приложением. Выберите другое сочетание.", arguments: ["F5"])
        }
    }

    private var keyIssue: String {
        if case .failed(let reason) = speech.keyState { return Self.explanation(reason) }
        return L10n.tr("Не удалось зарегистрировать горячую клавишу.")
    }

    var body: some View {
        SettingsCard(L10n.tr("Диктовка"), help: help) {
            SettingsSwitch(title: L10n.tr("Распознавать речь на этом Mac"),
                           isOn: Binding(get: { speech.enabled }, set: speech.setEnabled), hint: help)
                .disabled(speech.busy && !speech.enabled)
            Divider()
            let language = Self.name(speech.language)
            let shortcut = Self.keyLabel("⌃⌥D", available: !speech.enabled || speech.keyState == .ready)
            let functionKey = Self.keyLabel("F5", available: !speech.enabled || speech.keyState == .ready)
            let width = max(Self.menuWidth(shortcut), Self.menuWidth(functionKey))
            choice(L10n.tr("Язык диктовки"), value: language, width: max(width, Self.menuWidth(language))) {
                Picker(L10n.tr("Язык диктовки"), selection: Binding(get: { speech.language }, set: speech.selectLanguage)) {
                    ForEach(Self.choices, id: \.0) { item in Text(item.1).tag(item.0) }
                }
            }
            choice(L10n.tr("Клавиши диктовки"), value: speech.useF5 ? functionKey : shortcut, width: width) {
                Picker(L10n.tr("Клавиши диктовки"), selection: Binding(get: { speech.useF5 }, set: speech.setUseF5)) {
                    Text(shortcut).tag(false)
                    Text(functionKey).tag(true)
                }
            }
            if !speech.status.isEmpty {
                Text(speech.status).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if speech.keyState.canRetry {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(keyIssue).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(L10n.tr("Повторить")) { speech.retryMicrophoneKey() }
                        .disabled(speech.busy)
                }
            }
        }
    }
}
