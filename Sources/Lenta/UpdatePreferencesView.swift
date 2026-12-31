import LentaCore
import SwiftUI

struct UpdatePreferencesView: View {
    @ObservedObject var updater: AppUpdateService
    private var busy: Bool { updater.waitingForSync || updater.checking || ["checking", "downloading", "extracting", "installing"].contains(updater.stage) }
    private var badge: SidebarUpdateBadge { SidebarUpdateBadge(updates: updater) }
    private var schedule: String {
        L10n.tr("Автопроверка при запуске и каждые 6 часов только ищет новые версии. По вашей команде Lenta скачает обновление, проверит подпись и перезапустится.")
    }

    var body: some View {
        if updater.channelEnabled {
            updateControls
        } else {
            SettingsCard("Lenta \(updater.currentVersion)", searchHeading: L10n.tr("Обновления")) {
                LabeledContent(L10n.tr("Обновления"), value: updater.status)
            }
        }
    }

    private var updateControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard("Lenta \(updater.currentVersion)", help: schedule, searchHeading: L10n.tr("Обновления")) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        status.fixedSize()
                        Spacer(minLength: 8)
                        updateActions.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) { status; updateActions }
                }
                if updater.hasInstallOffer {
                    Text(L10n.tr("После установки Lenta перезапустится."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let progress = updater.progress, !updater.waitingForSync {
                    ProgressView(value: progress).tint(.orange).accessibilityLabel(updater.status)
                    if updater.stage == "downloading", updater.expectedBytes > 0 {
                        Text(L10n.tr("{0} из {1}", arguments: [String(describing: ByteCountFormatter.string(fromByteCount: Int64(updater.downloadedBytes), countStyle: .file)), String(describing: ByteCountFormatter.string(fromByteCount: Int64(updater.expectedBytes), countStyle: .file))]))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                let failed = updater.stage == "error"
                if let date = failed ? updater.lastCheckAttempt : updater.lastChecked {
                    let formatted = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale))
                    Text(failed ? L10n.tr("Последняя попытка проверки: {0}", arguments: [formatted])
                                : L10n.tr("Последняя проверка: {0}", arguments: [formatted]))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                SettingsSwitch(title: L10n.tr("Проверять автоматически"), isOn: $updater.automaticallyChecks, hint: schedule)
            }
            if updater.offeredVersion != nil, !updater.releaseNotes.isEmpty {
                Text(updater.releaseNotes).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
        .task { await updater.refreshIfNeeded() }
    }

    private var status: some View {
        HStack {
            Image(systemName: badge.symbol).foregroundStyle(badge.color).accessibilityHidden(true)
            Text(updater.status == L10n.tr("Обновления из GitHub Releases") ? "GitHub Releases" : updater.status)
                .fixedSize(horizontal: false, vertical: true).accessibilityLabel(updater.status)
            if busy && updater.progress == nil { ProgressView().controlSize(.small) }
        }
    }

    private var updateActions: some View {
        PreferenceActions {
            if updater.hasInstallOffer {
                let version = updater.offeredVersion ?? ""
                Button(updater.installTitle) { updater.installAndRestart(version: version) }
                    .buttonStyle(.borderedProminent)
                    .help(updater.installHint)
                    .accessibilityHint(updater.installHint)
            } else if !busy {
                Button(L10n.tr("Проверить")) { Task { await updater.check() } }
                    .accessibilityLabel(L10n.tr("Проверить обновления"))
                    .buttonStyle(.borderedProminent).settingsRow(L10n.tr("Проверить обновления"))
            }
            if updater.canCancelUpdate {
                Button(L10n.tr("Отменить")) { updater.cancelCurrentUpdate() }.keyboardShortcut(.cancelAction)
            }
        }
    }
}
