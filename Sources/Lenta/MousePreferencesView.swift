import LentaCore
import AppKit
import SwiftUI
import ApplicationServices

struct MousePreferencesView: View {
    @ObservedObject var mouse: MouseScrollController

    var body: some View {
        let scrollingHelp = L10n.tr("Настройки не влияют на тачпад, жесты и прокрутку с Ctrl или ⌘. Если драйвер мыши передаёт непрерывную прокрутку, она тоже не меняется.")
        let reverseTitle = L10n.tr("Реверс колеса мыши")
        let reverseHelp = L10n.tr("Меняет направление прокрутки колесом на противоположное. Направление прокрутки на тачпаде не меняется.")
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(L10n.tr("Прокрутка"), icon: "computermouse", help: [
                L10n.tr("Перед включением выключите другие программы изменения прокрутки, чтобы обработчики не накладывались."),
                scrollingHelp
            ]) {
                let status = mouse.enabled ? mouse.status : L10n.tr("Сейчас прокруткой управляет система.")
                Toggle(isOn: $mouse.enabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("Управление прокруткой мыши"))
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .accessibilityLabel(L10n.tr("Управление прокруткой мыши"))
                .accessibilityHint(status)
                .help(scrollingHelp).settingsRow(L10n.tr("Управление прокруткой мыши"))

                if mouse.enabled && PastePermission.usesScopedAccess {
                    AppPermissionPicker(title: L10n.tr("Выбрать приложение…")) { application in
                        PastePermission.requestAppAccess(for: application)
                        mouse.update()
                    }.settingsRow(L10n.tr("Выбрать приложение…"))
                } else if mouse.enabled && !PastePermission.Snapshot.read().legacyAllowed {
                    Button {
                        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(options)
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    } label: {
                        PreferenceActionLabel(title: L10n.tr("Открыть Универсальный доступ…"))
                    }.settingsRow(L10n.tr("Открыть Универсальный доступ…"))
                }
            }
            SettingsCard(L10n.tr("Параметры колеса"), icon: "slider.horizontal.3", help: [
                reverseTitle + ". " + reverseHelp,
                L10n.tr("Минимальный шаг") + ". " + L10n.tr("Помогает мышам с мелкими шагами колеса. Ноль сохраняет исходное расстояние; более крупные движения не ограничиваются."),
                L10n.tr("Скорость") + ". " + L10n.tr("Чем выше скорость, тем дальше сдвигается страница за один шаг колеса."),
                L10n.tr("Плавность колеса") + ". " + L10n.tr("Меньше — быстрее останавливается. Больше — мягче начало и затухание движения.")
                    + (PastePermission.usesScopedAccess ? " " + L10n.tr("Без отправки событий Лента сглаживает только последовательные шаги колеса.") : "")
            ]) {
                SettingsSwitch(title: reverseTitle, isOn: $mouse.reverse, hint: reverseHelp)
                Divider()
                SettingsSwitch(title: L10n.tr("Плавная прокрутка колесом"), isOn: $mouse.smooth, hint: scrollingHelp)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    wheelSettings
                }.disabled(!mouse.smooth)
                Divider()
                Button(L10n.tr("По умолчанию")) { mouse.restoreWheelDefaults() }.settingsRow(L10n.tr("По умолчанию"))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            SettingsCard(L10n.tr("Исключения для мыши"), icon: "app.badge", help: L10n.tr("В этих приложениях колесо остаётся системным. Выберите их по имени; изменения сохраняются сразу.")) {
                ExcludedApplicationsView(value: $mouse.excludedApps)
            }
        }
    }

    @ViewBuilder private var wheelSettings: some View {
        wheelSlider(L10n.tr("Минимальный шаг колеса"), value: $mouse.minimumStep, range: 0...80,
                    format: L10n.tr("%.0f пт").replacingOccurrences(of: "%.0f", with: "%.1f"))
            .help(L10n.tr("Помогает мышам с мелкими шагами колеса. Ноль сохраняет исходное расстояние; более крупные движения не ограничиваются."))
        wheelSlider(L10n.tr("Скорость колеса"), value: $mouse.speed, range: 0.5...3, format: "%.2f×")
            .help(L10n.tr("Чем выше скорость, тем дальше сдвигается страница за один шаг колеса."))
        wheelSlider(L10n.tr("Плавность колеса"), value: $mouse.duration, range: 0.1...5, format: "%.2f")
            .help(L10n.tr("Меньше — быстрее останавливается. Больше — мягче начало и затухание движения."))
    }

    private func wheelSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        let formatted = String(format: format, locale: L10n.locale, value.wrappedValue)
        return VStack(spacing: 3) {
            HStack {
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(formatted)
                    .monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            Slider(value: value, in: range).accessibilityLabel(title).accessibilityValue(formatted)
        }.settingsRow(title)
    }
}
