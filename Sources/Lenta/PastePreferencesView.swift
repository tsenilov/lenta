import LentaCore
import AppKit
import Combine
import SwiftUI

/// Apps are listed only while the settings UI is visible. The menu never
/// requests access until the user picks a specific running application.
struct AppPermissionPicker: View {
    let title: String
    let request: (NSRunningApplication) -> Void
    @State private var applications: [NSRunningApplication] = []

    var body: some View {
        Menu(title) {
            ForEach(applications, id: \.processIdentifier) { app in
                Button(app.localizedName ?? app.bundleIdentifier ?? "") {
                    if PastePermission.Target(app) != nil { request(app) }
                }
            }
            Divider()
            Button(L10n.tr("Открыть разрешения macOS")) { PastePermission.openAppPermissions() }
        }
        .fixedSize()
        .onAppear(perform: reload)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in reload() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in reload() }
    }

    private func reload() {
        var seen = Set<String>()
        applications = NSWorkspace.shared.runningApplications.filter { app in
            guard let target = PastePermission.Target(app) else { return false }
            return seen.insert(target.bundleID).inserted
        }.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }
}

struct PastePreferencesView: View {
    @ObservedObject var permission: PastePermission
    @State var inspected = false
    @State private var confirmReset = false
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            status
            if permission.selectedAppGranted {
                Text(verbatim: globalStatus)
                    .font(.caption).foregroundStyle(.secondary)
            }
            primaryAction
            PreferenceActions {
                if permission.needsApplicationChoice {
                    AppPermissionPicker(title: L10n.tr("Выбрать приложение…")) { app in
                        permission.setTarget(app)
                        permission.requestAccess()
                    }.settingsRow(L10n.tr("Выбрать приложение…"))
                }
                checkButton.settingsRow(L10n.tr("Проверить доступ"))
                if PastePermission.usesScopedAccess ? permission.snapshot.accessibility : !permission.allowed {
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
                Button { permission.copyDiagnostics() } label: {
                    PreferenceActionLabel(title: L10n.tr("Копировать диагностику"))
                }.settingsRow(L10n.tr("Копировать диагностику"))
                Button { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) } label: {
                    PreferenceActionLabel(title: L10n.tr("Показать Lenta в Finder"))
                }.settingsRow(L10n.tr("Показать Lenta в Finder"))
            }.font(.callout).controlSize(.small).buttonStyle(.link)
            if !PastePermission.usesScopedAccess {
                resetButton.settingsRow(L10n.tr("Сбросить разрешение только Lenta"))
            }
        }
        // The permissions page may remain open behind other windows for hours.
        // Update on reactivation and only refresh while this window is active.
        .task(id: activeState) {
            guard activeState != .inactive else { return }
            permission.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(permission.settingsReady ? 10 : 2), tolerance: .milliseconds(400)) }
                catch { return }
                guard !Task.isCancelled else { return }
                permission.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Scoped grants are refreshed by the active-window task above.
            if !PastePermission.usesScopedAccess { Task { await permission.checkAgain() } }
        }
    }

    private var status: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: permission.settingsReady ? "checkmark.circle.fill" : "info.circle")
                .foregroundStyle(permission.settingsReady ? Color.green : Color.secondary)
                .accessibilityHidden(true)
            Text(verbatim: statusText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func displayName(_ target: PastePermission.Target) -> String {
        L10n.language == .ru ? "«\(target.name)»" : target.name
    }

    private var statusText: String {
        if PastePermission.usesScopedAccess {
            if permission.targetDenied, let target = permission.target {
                return L10n.tr("Доступ для {0} не выдан", arguments: [displayName(target)])
            }
            if permission.selectedAppGranted, let target = permission.target {
                return L10n.tr("Доступ для {0} разрешён", arguments: [displayName(target)])
            }
            return globalStatus
        }
        if permission.allowed { return L10n.tr("Универсальный доступ разрешён") }
        return permission.restartNeeded ? L10n.tr("Доступ выдан — перезапустите Lenta") :
            L10n.tr("Сейчас вставляйте вручную через ⌘V.")
    }

    private var globalStatus: String {
        guard permission.snapshot.accessibility else {
            return L10n.tr("Общий доступ для автовставки и мыши не выдан.")
        }
        return permission.snapshot.eventPosting
            ? L10n.tr("Автовставка и мышь получили доступ ко всем приложениям.")
            : L10n.tr("Доступ ко всем приложениям разрешён. Отправка событий недоступна.")
    }

    @ViewBuilder private var primaryAction: some View {
        if PastePermission.usesScopedAccess {
            if !permission.snapshot.accessibility {
                let grant = Button(L10n.tr("Разрешить для всех приложений…")) { permission.openSettings() }
                    .settingsRow(L10n.tr("Разрешить для всех приложений…"))
                if permission.selectedAppGranted { grant.buttonStyle(.bordered) }
                else { grant.buttonStyle(.borderedProminent) }
            }
        } else if permission.restartNeeded {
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
