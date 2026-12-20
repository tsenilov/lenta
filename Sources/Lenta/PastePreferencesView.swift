import LentaCore
import AppKit
import Combine
import SwiftUI

struct PastePreferencesView: View {
    @ObservedObject var permission: PastePermission
    let slots: String
    @State var showOptions = false
    @State private var confirmReset = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    status.fixedSize()
                    Spacer()
                    diagnosticsButton.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) { status; diagnosticsButton }
            }
            if !permission.allowed || permission.restartNeeded { primaryAction }
            recoveryStatus
        }
        .sheet(isPresented: $showOptions) { diagnostics }
        .onAppear { permission.refresh() }
        .onReceive(timer) { _ in permission.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await permission.checkAgain() } }
    }

    private var diagnosticsButton: some View {
        Button(L10n.tr("Диагностика доступа")) { showOptions = true }
            .help(L10n.tr("Автовставка") + " · " + slots)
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
            Button(L10n.tr("Разрешить автовставку…")) { permission.requestAccess() }
                .buttonStyle(.borderedProminent)
        } else {
            Button(L10n.tr("Открыть разрешения macOS")) { permission.openSettings() }
        }
    }

    private var checkButton: some View {
        Button(permission.checking ? L10n.tr("Проверяем…") : L10n.tr("Проверить доступ")) {
            Task { await permission.checkAgain(force: true) }
        }.disabled(permission.checking)
    }

    @ViewBuilder private var recoveryStatus: some View {
        if let message = permission.recoveryStatus {
            Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Диагностика доступа")).font(.headline).accessibilityAddTraits(.isHeader)
            status
            PreferenceActions {
                primaryAction
                checkButton
                if !permission.allowed {
                    Button(L10n.tr("Открыть разрешения macOS")) { permission.openSettings() }
                }
            }
            recoveryStatus
            Divider()
            ScrollView {
                Text(permission.diagnosticText)
                    .font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 126)
            PreferenceActions {
                Button(L10n.tr("Копировать диагностику")) { permission.copyDiagnostics() }
                Button(L10n.tr("Показать Lenta в Finder")) { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
            }
            Divider()
            PreferenceActions {
                Button(L10n.tr("Сбросить разрешение только Lenta"), role: .destructive) { confirmReset = true }
                    .confirmationDialog(L10n.tr("Сбросить разрешение только Lenta"), isPresented: $confirmReset) {
                        Button(L10n.tr("Сбросить разрешение только Lenta"), role: .destructive) {
                            Task { await permission.resetAccess() }
                        }
                        Button(L10n.tr("Отменить"), role: .cancel) {}
                    } message: {
                        Text(L10n.tr("Используйте сброс, только если обычная проверка и перезапуск не помогли. Новое разрешение подтверждается в настройках macOS."))
                    }
                Button(L10n.tr("Закрыть")) { showOptions = false }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
