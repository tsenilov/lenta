import SwiftUI
import LentaCore

/// Keep the same label in the list, VoiceOver and the destructive confirmation.
/// Names can repeat after migration or when two Macs share a computer name.
struct SyncDeviceLabels<ID: Hashable> {
    private var labels = [ID: String]()

    init(_ devices: [(ID, String)], current: String, suffix: (ID) -> String) {
        func key(_ name: String) -> String {
            name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let local = key(current)
        let groups = Dictionary(grouping: devices, by: { key($0.1) })
        var reserved = Set(groups.keys)
        reserved.insert(local)
        for (name, group) in groups {
            if group.count == 1, name != local {
                labels[group[0].0] = group[0].1
                continue
            }
            let ids = group.map { suffix($0.0) }
            var length = 6
            while Set(ids.map { $0.prefix(length) }).count < ids.count,
                  length < (ids.first?.count ?? 0) { length += 2 }
            for ((id, title), token) in zip(group, ids) {
                let base = title + " · " + token.prefix(length)
                var label = base
                var index = 1
                // A user-supplied name may already contain the generated suffix.
                while !reserved.insert(key(label)).inserted {
                    index += 1
                    label = base + " (\(index))"
                }
                labels[id] = label
            }
        }
    }

    subscript(id: ID) -> String? { labels[id] }
}

/// Membership is independent of the local device storage list, which can
/// include restored archives, hidden histories and devices from older syncs.
struct SyncDevicePreferences<NameEditor: View, SharedControls: View>: View {
    @ObservedObject var model: AppModel
    let busy: Bool
    let jump: SettingsDestination.Jump?
    let connected: Bool
    let driveBadge: SidebarSyncBadge?
    let nameEditor: NameEditor
    let sharedControls: SharedControls
    @State private var changingMode = false
    @State private var change: Change?
    @State private var showingCompatibility = false
    @FocusState private var editingCode: Bool
    @State private var groupCode = ""
    @State private var selectedMember: SimpleDriveDevices.Member?
    @State private var selectedPeer: CloudTrustV2.Device?
    @State private var disconnecting = false
    @State private var revoking = false
    @State private var operationError: String?

    private var blocked: Bool { busy || !model.canUseGoogleDrive || model.temporaryStorage }
    private var groupID: UUID? { UUID(uuidString: groupCode.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var intro: String {
        L10n.tr("Прежний обмен на этом Mac прекратится. В группу попадут только новые записи этого Mac.")
            + " " + L10n.tr("На случай потери всех Mac сохраните полный архив в файл.")
    }

    var body: some View {
        let enrolled = connected && !model.simpleDeviceDisconnected && !model.sharedFolderNeedsConsent &&
            model.syncEnrollment != .unresolved
        if enrolled && (model.syncEnrollment == .simple || model.protectedSyncState != nil) {
            devices
        } else {
            nameEditor
        }
        SettingsCard(L10n.tr("Настройки"), icon: "slider.horizontal.3", help: [
            L10n.tr("При подключении Lenta применит настройки из Google Drive. Выключите, чтобы настроить этот Mac отдельно."),
            L10n.tr("Без подключения к Google Drive настройки хранятся на этом Mac.")
        ]) {
            sharedControls
        }
        if enrolled {
            protection
                .onChange(of: jump, initial: true) {
                    if let target = jump?.target, target.page == .sync,
                       target.heading == L10n.tr("Защищённая синхронизация"),
                       [L10n.tr("Код группы"), L10n.tr("Подключиться к группе"),
                        L10n.tr("Создать защищённую группу")].contains(target.row ?? "") {
                        showingCompatibility = true
                    }
                }
        }
    }

    private var devices: some View {
        let local = model.deviceName
        let simple = SyncDeviceLabels(model.simpleConnectedDevices.filter { !$0.isCurrent }.map {
            ($0.id, $0.device.name)
        }, current: local) { $0.uuidString.replacingOccurrences(of: "-", with: "") }
        let peers = model.protectedSyncState?.trusted ?? []
        let known = peers.isEmpty ? [:] : Dictionary(model.knownDevices.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let protected = SyncDeviceLabels(peers.map { device in
            (device.id, device.historyDeviceID.flatMap { known[$0] } ?? fallbackName(device))
        }, current: local) { $0.map { String(format: "%02X", $0) }.joined() }
        return SettingsCard(L10n.tr("Устройства Ленты"), icon: "laptopcomputer", help:
            model.syncEnrollment == .simple ? L10n.tr("Штатная Лента остановит обмен при следующем подключении. История на этом устройстве останется.")
                : L10n.tr("Отозванный Mac сохранит уже скачанные данные. Лента покажет, какие устройства прекратили отправку новых записей.")) {
            if model.syncEnrollment == .simple {
                simpleDevices(simple)
            } else if let state = model.protectedSyncState {
                deviceLabel(model.deviceName, current: true, date: model.lastSyncedAt)
                nameEditor
                ForEach(state.trusted, id: \.id) { device in
                    Divider()
                    let name = protected[device.id] ?? deviceName(device)
                    deviceRow(name, current: false, date: nil) {
                        selectedPeer = device
                        revoking = true
                    }
                }
                if state.pending > 0 {
                    note(L10n.tr("Ожидают подтверждения: {0}", arguments: [state.waitingFor.map(deviceName).joined(separator: ", ")]))
                } else if state.confirmed > 0 {
                    note(L10n.tr("Все известные устройства подтвердили отзыв."))
                }
            }
            if let operationError {
                Label(operationError, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert(disconnectTitle(selectedMember.map { $0.isCurrent ? local : simple[$0.id] ?? $0.device.name }), isPresented: $disconnecting, presenting: selectedMember) { member in
            Button(L10n.tr("Отмена"), role: .cancel) {}
            Button(L10n.tr("Отключить"), role: .destructive) {
                operationError = nil
                Task {
                    do { try await model.disconnectSyncDevice(member) }
                    catch { operationError = error.localizedDescription }
                }
            }.disabled(blocked || !model.simpleConnectedDevices.contains(member))
        } message: { member in
            Text(member.isCurrent ? L10n.tr("Лента отметит этот Mac как отключённый и выйдет из Google. Для повторного подключения потребуется вход. История останется на этом Mac.")
                 : L10n.tr("Штатная Лента остановит обмен при следующем подключении. История на этом устройстве останется."))
        }
        .alert(disconnectTitle(selectedPeer.map { protected[$0.id] ?? deviceName($0) }), isPresented: $revoking, presenting: selectedPeer) { peer in
            Button(L10n.tr("Отмена"), role: .cancel) {}
            Button(L10n.tr("Отозвать доступ"), role: .destructive) {
                Task { await model.revokeProtectedPeer(peer) }
            }.disabled(blocked || model.protectedSyncState?.trusted.contains(peer) != true)
        } message: { _ in
            Text(L10n.tr("Отозванный Mac сохранит уже скачанные данные. Лента покажет, какие устройства прекратили отправку новых записей."))
        }
    }

    @ViewBuilder private func simpleDevices(_ labels: SyncDeviceLabels<UUID>) -> some View {
        let members = model.simpleConnectedDevices
        let hasCurrent = members.contains(where: \.isCurrent)
        if !hasCurrent {
            deviceLabel(model.deviceName, current: true, date: model.lastSyncedAt)
            nameEditor
        }
        ForEach(members) { member in
            if !hasCurrent || members.first?.id != member.id { Divider() }
            let name = member.isCurrent ? model.deviceName : labels[member.id] ?? member.device.name
            let seen = member.isCurrent ? model.lastSyncedAt ?? member.device.lastSeen : member.device.lastSeen
            deviceRow(name, current: member.isCurrent, date: seen) {
                selectedMember = member
                disconnecting = true
            }
            if member.isCurrent { nameEditor }
        }
    }

    private func disconnectTitle(_ name: String?) -> String {
        L10n.tr("Отключить «{0}»?", arguments: [name ?? "Mac"])
    }

    private func deviceRow(_ name: String, current: Bool, date: Date?, action: @escaping () -> Void) -> some View {
        let button = Button(L10n.tr("Отключить"), action: action)
            .accessibilityLabel(L10n.tr("Отключить") + " · " + name + (current ? " · " + L10n.tr("Этот Mac") : ""))
            .disabled(blocked)
        return HStack(spacing: 10) {
            deviceLabel(name, current: current, date: date)
                .frame(maxWidth: .infinity, alignment: .leading)
            button.fixedSize()
        }
    }

    private func deviceLabel(_ name: String, current: Bool, date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name + (current ? " · " + L10n.tr("Этот Mac") : "")).fixedSize(horizontal: false, vertical: true)
                .privacySensitive()
            if let detail = deviceExchangeDetail(current: current, date: date, driveBadge: driveBadge) {
                note(detail)
            }
        }
    }

    private func deviceName(_ device: CloudTrustV2.Device) -> String {
        if let id = device.historyDeviceID, let name = model.knownDevices.first(where: { $0.id == id })?.name { return name }
        return fallbackName(device)
    }

    private func fallbackName(_ device: CloudTrustV2.Device) -> String {
        "Mac " + device.id.prefix(4).map { String(format: "%02X", $0) }.joined()
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private enum Change {
        case protect, legacyGroup, simple, convert

        var title: String {
            switch self {
            case .protect: return L10n.tr("Включить защиту…")
            case .legacyGroup: return L10n.tr("Создать защищённую группу")
            case .simple: return L10n.tr("Включить простой вход…")
            case .convert: return L10n.tr("Перейти на обычную синхронизацию…")
            }
        }
    }

    private var protection: some View {
        SettingsCard(L10n.tr("Подключение новых Mac"), icon: "lock.shield", help:
            L10n.tr("Google Drive доставляет зашифрованные записи и подтверждения отзыва. Каждое устройство прекращает отправку отключённому Mac и подтверждает смену ключа. Офлайн-устройства подтвердят переход после подключения."),
                     searchHeading: L10n.tr("Защищённая синхронизация")) {
            Group {
                if let notice = model.protectedInvitationNotice { note(notice) }
                switch model.syncEnrollment {
                case .unresolved: EmptyView()
                case .simple:
                    PreferenceControlLayout(title: L10n.tr("Достаточно входа через Google")) {
                        modeButton(.protect).accessibilityHint(L10n.tr("Достаточно входа через Google"))
                    }
                case .legacy:
                    if model.canEnableSimpleSync { modeButton(.simple) }
                    compatibility
                case .waitingForProtected:
                    note(L10n.tr("Подтверждение на другом Mac"))
                    guest
                    if model.protectedPairingReview == nil { compatibility }
                case .protectedGroup:
                    if let state = model.protectedSyncState {
                        note(L10n.tr("Подтверждение на другом Mac"))
                        if model.driveLocation.folderID == nil { host }
                        groupDetails(state)
                        if model.canConvertProtectedSyncToSimple {
                            Divider()
                            modeButton(.convert)
                        }
                    } else if model.protectedInvitationNotice == nil {
                        note(model.syncSummary)
                    }
                }
            }.disabled(blocked)
        }
        .alert(change == .legacyGroup ? L10n.tr("Создать отдельную группу?") : change?.title ?? "",
               isPresented: $changingMode, presenting: change) { action in
            Button(L10n.tr("Отмена"), role: .cancel) {}
            Button(L10n.tr("Продолжить сейчас")) {
                Task {
                    switch action {
                    case .protect where model.syncEnrollment == .simple: await model.createOptionalProtection()
                    case .legacyGroup where model.syncEnrollment == .legacy: await model.activateProtectedSync(group: UUID())
                    case .simple where model.canEnableSimpleSync: await model.enableSimpleSync()
                    case .convert where model.canConvertProtectedSyncToSimple: await model.convertProtectedSyncToSimple()
                    default: return
                    }
                }
            }
        } message: { action in
            switch action {
            case .convert:
                Text(L10n.tr("Новые записи с этого Mac будут доступны после входа в Google. Прежняя защищённая история останется на устройствах. Остальные Mac могут перейти в обычный режим отдельно."))
            case .simple:
                Text(L10n.tr("Лента отправит историю этого Mac на Google Drive. На других Mac для доступа к ней будет достаточно войти в тот же аккаунт Google.")
                     + " " + L10n.tr("История на этом Mac сохранится."))
            case .protect, .legacyGroup:
                Text(intro)
            }
        }
    }

    private func modeButton(_ action: Change) -> some View {
        Button {
            change = action
            changingMode = true
        } label: { PreferenceActionLabel(title: action.title) }
            .settingsRow(action.title)
    }

    @ViewBuilder private var host: some View {
        if let invitation = model.protectedInvitation {
            if model.protectedPairingRequests.isEmpty && model.protectedInvitationNotice == nil {
                note(L10n.tr("На другом Mac выберите «Найти приглашение»."))
            }
            expiration(invitation)
            ForEach(model.protectedPairingRequests) { review in
                Divider()
                comparison(review)
                Button(L10n.tr("Код совпадает")) {
                    Task { await model.approveProtectedInvitation(review) }
                }.accessibilityLabel(L10n.tr("Код совпадает") + " · " + deviceName(review.device))
            }
        } else {
            Button(L10n.tr("Пригласить Mac")) { Task { await model.openProtectedInvitation() } }
                .settingsRow(L10n.tr("Пригласить Mac"))
        }
    }

    @ViewBuilder private var guest: some View {
        if let review = model.protectedPairingReview {
            comparison(review)
            expiration(review.invitation)
            if model.protectedPairingApproved {
                note(intro)
                Button(L10n.tr("Завершить подключение")) {
                    Task {
                        guard model.protectedPairingReview == review, model.protectedPairingApproved else { return }
                        await model.finishProtectedInvitation()
                    }
                }.settingsRow(L10n.tr("Завершить подключение"))
            } else {
                note(L10n.tr("Ожидают подтверждения: {0}", arguments: [deviceName(review.device)]))
            }
        } else {
            Button(L10n.tr("Найти приглашение")) { Task { await model.findProtectedInvitations() } }
                .settingsRow(L10n.tr("Найти приглашение"))
            ForEach(model.protectedInvitations) { invitation in
                Divider()
                let name = deviceName(invitation.device)
                Text(name).fixedSize(horizontal: false, vertical: true)
                expiration(invitation)
                Button(L10n.tr("Подключиться к группе")) {
                    Task { await model.requestProtectedInvitation(invitation) }
                }.accessibilityLabel(L10n.tr("Подключиться к группе") + " · " + name)
            }
        }
    }

    private func expiration(_ invitation: ProtectedPairing.Invitation) -> some View {
        let time = invitation.expiresAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.locale))
        return note(L10n.tr("Приглашение действует до {0}.", arguments: [time]))
    }

    @ViewBuilder private func comparison(_ review: ProtectedPairing.Review) -> some View {
        Text(deviceName(review.device)).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        note(L10n.tr("Сверьте код на обоих Mac и подтвердите на каждом."))
        Text(review.fingerprint).font(.body.monospaced()).fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(L10n.tr("Код") + " " + review.fingerprint.map { $0 == " " ? ", " : String($0) }.joined(separator: " "))
    }

    private var compatibility: some View {
        DisclosureGroup(isExpanded: $showingCompatibility) {
            VStack(alignment: .leading, spacing: 8) {
                note(intro)
                TextField(L10n.tr("Код группы"), text: $groupCode).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(L10n.tr("Код группы")).focused($editingCode).privacySensitive()
                    .task(id: jump?.request) {
                        if jump?.target.row == L10n.tr("Код группы"), !blocked { editingCode = true }
                    }
                Button(L10n.tr("Подключиться к группе")) {
                    guard let groupID else { return }
                    Task {
                        if await model.joinProtectedSync(group: groupID) {
                            showingCompatibility = false
                            groupCode = ""
                        }
                    }
                }.disabled(groupID == nil).settingsRow(L10n.tr("Подключиться к группе"))
                if model.syncEnrollment == .legacy { modeButton(.legacyGroup) }
            }
        } label: { Text(L10n.tr("Код группы")) }
        .settingsRow(L10n.tr("Код группы"))
    }

    @ViewBuilder private func groupDetails(_ state: ProtectedCloudSync.ViewState) -> some View {
        DisclosureGroup(isExpanded: $showingCompatibility) {
            Text(state.group.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } label: { Text(L10n.tr("Код группы")) }
        .settingsRow(L10n.tr("Код группы"))
        ForEach(state.candidates) { peer in
            Divider()
            Text(deviceName(peer.device)).fixedSize(horizontal: false, vertical: true)
            if let fingerprint = peer.fingerprint {
                Text(fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if peer.request == nil {
                Button(L10n.tr("Предложить сопряжение")) {
                    Task { await model.proveProtectedPairing(peer) }
                }
            } else {
                Button(L10n.tr("Код совпадает")) {
                    Task { await model.approveProtectedPeer(peer) }
                }
            }
        }
    }
}

@MainActor
func deviceExchangeDetail(current: Bool, date: Date?, driveBadge: SidebarSyncBadge?) -> String? {
    guard let date else { return L10n.tr("Время обмена неизвестно") }
    if current && driveBadge == .completed(date) { return nil }
    return SidebarSyncBadge.completed(date).accessibilityValue
}
