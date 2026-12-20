import LentaCore
import AppKit
import Combine
import SwiftUI

struct PastePreferencesView: View {
    @ObservedObject var permission: PastePermission
    @State var inspected = false
    @State private var confirmReset = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            status
            PreferenceActions {
                primaryAction
                checkButton.settingsRow(L10n.tr("Проверить доступ"))
                if !permission.allowed {
                    Button(L10n.tr("Открыть разрешения macOS")) { permission.openSettings() }.settingsRow(L10n.tr("Открыть разрешения macOS"))
                }
            }
            recoveryStatus
            if inspected {
                Text(verbatim: permission.diagnosticText)
                    .textSelection(.enabled).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(L10n.tr("Диагностика доступа"))
                    .accessibilityValue(permission.diagnosticText)
            }
            Divider()
            PreferenceActions {
                Button(L10n.tr("Копировать диагностику")) { permission.copyDiagnostics() }.settingsRow(L10n.tr("Копировать диагностику"))
                Button(L10n.tr("Показать Lenta в Finder")) { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }.settingsRow(L10n.tr("Показать Lenta в Finder"))
            }
            resetButton.settingsRow(L10n.tr("Сбросить разрешение только Lenta"))
        }
        .onAppear { permission.refresh() }
        .onReceive(timer) { _ in permission.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await permission.checkAgain() } }
    }

    private var status: some View {
        HStack(spacing: 6) {
            Image(systemName: permission.allowed ? "checkmark.circle.fill" : "info.circle")
                .foregroundStyle(permission.allowed ? Color.green : Color.secondary)
                .accessibilityHidden(true)
            Text(permission.allowed ? L10n.tr("Универсальный доступ разрешён") :
                    permission.restartNeeded ? L10n.tr("Доступ выдан — перезапустите Lenta") :
                    L10n.tr("Сейчас вставляйте вручную через ⌘V."))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var primaryAction: some View {
        if permission.restartNeeded {
            Button(L10n.tr("Перезапустить Lenta")) { permission.restartApplication() }
                .buttonStyle(.borderedProminent)
        } else if !permission.allowed {
            Button(L10n.tr("Разрешить автовставку…")) { permission.requestAccess() }.settingsRow(L10n.tr("Разрешить автовставку…"))
                .buttonStyle(.borderedProminent)
        } else {
            Button(L10n.tr("Открыть разрешения macOS")) { permission.openSettings() }.settingsRow(L10n.tr("Открыть разрешения macOS"))
        }
    }

    private var checkButton: some View {
        Button(permission.checking ? L10n.tr("Проверяем…") : L10n.tr("Проверить доступ")) {
            Task { await permission.checkAgain(force: true); inspected = true }
        }.disabled(permission.checking)
    }

    @ViewBuilder private var recoveryStatus: some View {
        if let message = permission.recoveryStatus {
            Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var resetButton: some View {
        Button(L10n.tr("Сбросить разрешение только Lenta"), role: .destructive) { confirmReset = true }
            .confirmationDialog(L10n.tr("Сбросить разрешение только Lenta"), isPresented: $confirmReset) {
                Button(L10n.tr("Сбросить разрешение только Lenta"), role: .destructive) {
                    Task { await permission.resetAccess() }
                }
                Button(L10n.tr("Отменить"), role: .cancel) {}
            } message: {
                Text(L10n.tr("Используйте сброс, только если обычная проверка и перезапуск не помогли. Новое разрешение подтверждается в настройках macOS."))
            }
            .buttonStyle(.borderless).font(.callout)
    }
}
