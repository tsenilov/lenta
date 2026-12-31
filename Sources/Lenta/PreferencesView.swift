import LentaCore
import AppKit
import SwiftUI

struct PreferencesView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var style: ThemeAppearance { ThemeAppearance(theme: model.theme, scheme: scheme, contrast: contrast) }

    enum Page: String, CaseIterable {
        case general = "Основные", sync = "Синхронизация", privacy = "Приватность"
        case mouse = "Мышь", keyboard = "Клавиши"
        case data = "Данные и копии", updates = "Обновления"

        func adjacent(down: Bool) -> Self? {
            guard let index = Self.allCases.firstIndex(of: self) else { return nil }
            let next = index + (down ? 1 : -1)
            return Self.allCases.indices.contains(next) ? Self.allCases[next] : nil
        }
    }
    @ObservedObject var model: AppModel
    @ObservedObject var auth: GoogleOAuth
    @State var page: Page = .general
    var showPasteOptions = false
    @State private var deviceNameDraft = ""
    @State private var message = ""
    @State private var isError = false
    @State private var storageSection: StorageManagementView.Section?
    @State private var confirmCleanup = false
    @State private var keyboardError: (action: ShortcutAction, message: String)?
    @State private var retention = RetentionSelection()
    @State private var settingsQuery = ""
    @State private var confirmingLocalDisconnect = false
    @State private var jump: SettingsDestination.Jump?
    @State private var availableRows: [Page: Set<SettingsDestination.Row>] = [:]
    @FocusState private var finding: Bool
    @FocusState private var focusedPage: Page?

    var body: some View {
        VStack(spacing: 0) {
            if page != .sync, let recovery = model.googleRecoveryRequired {
                googleRecoveryBanner(recovery)
            }
            if !message.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? .orange : .green)
                    Text(message).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { message = "" } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help(L10n.tr("Закрыть")).accessibilityLabel(L10n.tr("Закрыть"))
                }.padding(12).background(isError ? Color.orange.opacity(0.08) : Color.green.opacity(0.08))
            }
            HStack(spacing: 0) {
                sidebar
                Divider()
                detailPane
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 560, minHeight: 500)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(style.canvas.overlay(Color.primary.opacity(model.theme == .system ? (scheme == .dark ? 0.025 : 0.032) : 0)))
        .tint(model.theme == .system ? nil : style.accent)
        .environment(\.settingsTheme, model.theme)
        .environment(\.locale, L10n.locale)
        .onAppear {
            deviceNameDraft = model.deviceName
            if showPasteOptions {
                reveal(SettingsDestination(page: .general, heading: L10n.tr("Автовставка"), label: L10n.tr("Диагностика доступа")))
            }
        }
        .onReceive(model.shortcuts.objectWillChange) { model.objectWillChange.send() }
        .onReceive(model.$error) { error in if let error { feedback(error, error: true) } }
        .sheet(item: $storageSection) { StorageManagementView(model: model, section: $0) }
    }

    // Conditional actions may be hidden (for example, when signed out).
    // Only the rows currently rendered can receive the highlight.
    private var destination: SettingsDestination? {
        guard var target = jump?.target, target.page == page else { return nil }
        if target.page == .sync,
           [L10n.tr("Защищённая синхронизация"), L10n.tr("Устройства Ленты")].contains(target.heading),
           !auth.connected || model.simpleDeviceDisconnected || model.sharedFolderNeedsConsent || model.syncEnrollment == .unresolved {
            return SettingsDestination(page: .sync, heading: "Google Drive", label: "Google Drive")
        }
        if target.page == .sync, target.heading == L10n.tr("Устройства Ленты"),
           model.syncEnrollment != .simple && model.protectedSyncState == nil {
            return SettingsDestination(page: .sync, heading: L10n.tr("Защищённая синхронизация"), label: L10n.tr("Защищённая синхронизация"))
        }
        // A newly selected page has not delivered its row preferences yet.
        // Don't scroll to the heading first and race the actual row jump.
        if let row = target.rowID {
            guard let rendered = availableRows[page] else { return nil }
            if !rendered.contains(row) { target.row = nil }
        }
        return target
    }

    private struct ScrollRequest: Equatable {
        let jump: SettingsDestination.Jump
        let heading: String
        let row: SettingsDestination.Row?
    }

    private var detailPane: some View {
        let renderedPage = page
        let request = jump.flatMap { jump in
            destination.map { ScrollRequest(jump: jump, heading: $0.heading, row: $0.rowID) }
        }
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.tr(page.rawValue))
                        .font(model.theme.typeface(21, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    switch page {
                    case .general: general
                    case .sync: synchronization
                    case .privacy: privacy
                    case .mouse: MousePreferencesView(mouse: model.mouse, permission: model.pastePermission)
                    case .keyboard: keyboard
                    case .data:
                        storage
                        if model.needsBackupConnection {
                            Button {
                                reveal(SettingsDestination(page: .sync, heading: "Google Drive", label: "Google Drive"))
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "cloud").frame(width: 17).accessibilityHidden(true)
                                    Text("Google Drive").fontWeight(.medium)
                                    Spacer(minLength: 0)
                                    Text(L10n.tr("Не подключён"))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Image(systemName: "chevron.right").font(.caption)
                                        .foregroundStyle(.secondary).accessibilityHidden(true)
                                }
                                .font(.callout)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .contentShape(Rectangle())
                                .background(Color.primary.opacity(0.045),
                                            in: RoundedRectangle(cornerRadius: model.theme.controlRadius))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("Настройки Google Drive…"))
                            .accessibilityValue(L10n.tr("Не подключён"))
                            .help(L10n.tr("Настройки Google Drive…"))
                        }
                        FullArchivePreferencesView(model: model)
                        BackupPreferencesView(model: model)
                        deviceStorage
                    case .updates: UpdatePreferencesView(updater: model.updates)
                    }
                }.frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 24)
                    .background(ThinScrollbars(identifier: "lenta.settings.content", mouse: model.mouse))
            }
            .onPreferenceChange(SettingsRowsKey.self) { availableRows[renderedPage] = $0 }
            .environment(\.settingsHighlight, destination)
            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            .onAppear { if page == .general { model.refreshClipboardAccess() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if page == .general { model.refreshClipboardAccess() }
            }
            // A new page can report its rows after the first layout pass.
            // Repeat the scroll if the destination resolves from heading to row.
            .task(id: request) {
                guard let request, request.jump.target.page == page else { return }
                // Native shortcut recorders can change the document height
                // after the initial SwiftUI layout on a cold launch.
                for delay in [Duration.zero, .milliseconds(80), .milliseconds(160)] {
                    if delay == .zero { await Task.yield() }
                    else { try? await Task.sleep(for: delay) }
                    guard !Task.isCancelled, jump == request.jump,
                          destination?.rowID == request.row, destination?.heading == request.heading else { return }
                    if let row = request.row {
                        if page == .general && request.heading == L10n.tr("Вид панели") {
                            // Keep the page title in view when the control already fits.
                            reader.scrollTo(row)
                        } else if page == .mouse && request.heading == L10n.tr("Параметры колеса") {
                            // Keep the system/managed scrolling status above wheel controls in view.
                            reader.scrollTo(row, anchor: UnitPoint(x: 0.5, y: 0.68))
                        } else {
                            reader.scrollTo(row, anchor: .center)
                        }
                    } else {
                        reader.scrollTo(request.heading, anchor: .top)
                    }
                }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled, jump == request.jump { jump = nil }
            }
        }.id(renderedPage)
    }

    private func reveal(_ target: SettingsDestination) {
        settingsQuery = ""
        finding = false
        if target.page != page { availableRows[target.page] = nil }
        page = target.page
        jump = target.storageSection == nil ? .init(target: target) : nil
        storageSection = target.storageSection
    }

    // Match the controls rendered in PastePreferencesView and MousePreferencesView.
    // A single denied destination affects paste even when global scrolling works.
    static func isPermissionActionVisible(_ item: SettingsDestination, permission: PastePermission,
                                          mouseEnabled: Bool, scoped: Bool = PastePermission.usesScopedAccess) -> Bool {
        guard let row = item.row else { return true }
        switch item.page {
        case .general:
            if row == L10n.tr("Выбрать приложение…") { return scoped && permission.needsApplicationChoice }
            if row == L10n.tr("Разрешить для всех приложений…") { return scoped && !permission.snapshot.accessibility }
            if row == L10n.tr("Разрешить автовставку…") { return !scoped && !permission.allowed && !permission.restartNeeded }
            if row == L10n.tr("Открыть разрешения macOS") { return !scoped || permission.snapshot.accessibility }
        case .mouse:
            if row == L10n.tr("Выбрать приложение…") || row == L10n.tr("Разрешить для всех приложений…") {
                return scoped && mouseEnabled && !PasteEventPoster.canPostShortcut(permission.snapshot)
            }
            if row == L10n.tr("Открыть Универсальный доступ…") {
                return !scoped && mouseEnabled && !permission.snapshot.legacyAllowed
            }
        default: break
        }
        return true
    }

    func resolveSearchResult(_ item: SettingsDestination) -> SettingsDestination? {
        guard Self.isPermissionActionVisible(item, permission: model.pastePermission,
                                             mouseEnabled: model.mouse.enabled) else { return nil }
        // A signed-out account has no remote backup controls to reveal.
        // Keep local exports, restore and the two schedules reachable.
        if item.page == .data, model.needsBackupConnection,
           item.row == L10n.tr("Копии на Google Drive…") || item.row == L10n.tr("Создать копию сейчас") {
            let awaiting = auth.signingIn || model.reconnectingGoogleDrive
            let action = primaryDriveAction.searchRow
            let reason = awaiting ? L10n.tr("Ожидаем подтверждение в браузере") : L10n.tr("Сначала подключите Google Drive.")
            return SettingsDestination(page: .sync, heading: "Google Drive", label: action ?? "Google Drive",
                                       row: action, reason: reason)
        }
        guard item.page == .sync else { return item }
        if item.heading == "Google Drive", let row = item.row {
            let accountVisible = auth.connected && !auth.signingIn && !model.reconnectingGoogleDrive
            if row == L10n.tr("Выйти из Google") { return accountVisible ? item : nil }
            if row == L10n.tr("Переподключить Google Drive…") {
                return accountVisible && model.canUseGoogleDrive && !model.simpleDeviceDisconnected ? item : nil
            }
            guard row == primaryDriveAction.searchRow else { return nil }
            if row == L10n.tr("Синхронизировать сейчас") {
                return SettingsDestination(page: .sync, heading: item.heading, label: driveSyncActionTitle, row: row)
            }
        }
        if item.row == L10n.tr("Сохранить имя Mac") && model.simpleDeviceDisconnected { return nil }
        if item.heading == L10n.tr("Папка Google Drive") {
            if inlineFolder {
                return SettingsDestination(page: .sync, heading: "Google Drive", label: item.heading, row: item.heading)
            }
            if item.row == L10n.tr("Подключить с выбором папки…") && model.canUseGoogleDrive { return nil }
            if item.row == L10n.tr("Синхронизировать конкретную папку…") &&
                (!model.canUseGoogleDrive || model.syncEnrollment == .simple) { return nil }
        }
        let protection = L10n.tr("Защищённая синхронизация")
        guard item.heading == protection || item.heading == L10n.tr("Устройства Ленты") else { return item }
        func drive(_ action: String? = nil, reason: String? = nil) -> SettingsDestination {
            SettingsDestination(page: .sync, heading: "Google Drive", label: action ?? "Google Drive",
                                row: action, reason: reason ?? item.label)
        }
        if auth.signingIn || model.reconnectingGoogleDrive { return drive(reason: L10n.tr("Ожидаем подтверждение в браузере")) }
        if model.temporaryStorage || auth.signInBlock != nil || model.changingDriveLocation { return drive() }
        if model.simpleDeviceDisconnected { return drive(L10n.tr("Подключиться снова"), reason: L10n.tr("Этот Mac отключён от синхронизации.")) }
        if !auth.connected {
            return drive(auth.configured ? L10n.tr("Войти через Google") : nil, reason: L10n.tr("Сначала подключите Google Drive."))
        }
        if model.sharedFolderNeedsConsent { return drive(L10n.tr("Доверять этой папке")) }
        if model.syncEnrollment == .unresolved { return drive() }
        if item.heading == protection {
            func step(_ action: String? = nil) -> SettingsDestination {
                SettingsDestination(page: .sync, heading: protection, label: action ?? protection, row: action, reason: item.label)
            }
            switch model.syncEnrollment {
            case .simple:
                return SettingsDestination(page: .sync, heading: protection, label: L10n.tr("Включить защиту…"),
                                           row: L10n.tr("Включить защиту…"), reason: L10n.tr("Достаточно входа через Google"))
            case .waitingForProtected where model.protectedPairingReview != nil:
                return step(model.protectedPairingApproved ? L10n.tr("Завершить подключение") : nil)
            case .protectedGroup where model.protectedSyncState == nil:
                return step()
            default: break
            }
        }
        return item
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                BrandMark(size: 28)
                Text("Lenta").font(model.theme.typeface(17, weight: .semibold))
            }.padding(.horizontal, 8).padding(.bottom, 8)
            SettingsFindField(query: $settingsQuery, focused: $finding, manualOrder: !model.historyOrder.isEmpty,
                              permission: model.pastePermission, resolve: resolveSearchResult, icon: pageIcon, reveal: reveal)
            if settingsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollViewReader { reader in
                    ScrollView { pages }
                        .scrollIndicators(.hidden)
                        .onChange(of: page, initial: true) { reader.scrollTo(page) }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 16)
        .frame(width: 178).frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.029))
    }

    private var pages: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Page.allCases, id: \.self) { item in
                if item == .mouse || item == .data { Divider().padding(.vertical, 6) }
                Button { selectPage(item) } label: {
                    SettingsSidebarLabel(icon: pageIcon(item), title: L10n.tr(item.rawValue), selected: page == item)
                }
                .buttonStyle(.plain).accessibilityAddTraits(page == item ? .isSelected : [])
                .focused($focusedPage, equals: item)
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    guard press.modifiers.intersection([.command, .option, .shift, .control]).isEmpty else { return .ignored }
                    if let next = item.adjacent(down: press.key == .downArrow) { selectPage(next) }
                    return .handled
                }
                .id(item)
            }
        }
    }

    private func selectPage(_ item: Page) {
        jump = nil
        finding = false
        focusedPage = item
        page = item
    }

    private var googleBusy: Bool {
        model.syncing || model.changingDriveLocation || model.archiveBusy || model.settingsCloudBusy ||
        model.onboardingDriveFolder || auth.signingIn || model.reconnectingGoogleDrive
    }


    private func googleRecoveryTitle(_ scope: GoogleOAuth.RecoveryScope) -> String {
        switch scope {
        case .account: return L10n.tr("Требуется повторный вход")
        case .folder: return L10n.tr("Требуется доступ к папке")
        }
    }

    private func googleRecoveryInstructions(_ scope: GoogleOAuth.RecoveryScope) -> String {
        switch scope {
        case .account: return L10n.tr("Выберите прежний Google-аккаунт и подтвердите доступ. Локальная история сохранена.")
        case .folder: return L10n.tr("Выберите прежний Google-аккаунт и ту же папку Google Drive. Локальная история сохранена.")
        }
    }

    private func googleRecoveryBanner(_ scope: GoogleOAuth.RecoveryScope) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 8) {
                Text("Google Drive · " + googleRecoveryTitle(scope)).font(.callout.weight(.medium))
                Text(googleRecoveryInstructions(scope)).font(.caption).fixedSize(horizontal: false, vertical: true)
                Button { reconnectGoogle() } label: { PreferenceActionLabel(title: L10n.tr("Восстановить доступ к Google Drive…")) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(googleBusy || model.temporaryStorage)
            }
            Spacer(minLength: 0)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.08))
    }

    // The settings page can replace the sidebar badge with an account or protection notice.
    var driveBadge: SidebarSyncBadge? {
        guard auth.connected, !auth.signingIn, !model.reconnectingGoogleDrive, !model.simpleDeviceDisconnected,
              !model.temporaryStorage, auth.signInBlock == nil, !auth.needsFreshSignIn,
              model.googleRecoveryRequired == nil else { return nil }
        if model.syncEnrollment == .waitingForProtected && !model.syncWaitingForNetwork && !model.syncFailed {
            return nil
        }
        return SidebarSyncBadge(model: model)
    }

    private var showsNetworkRetry: Bool {
        model.syncWaitingForNetwork && !googleBusy && model.syncEnrollment != .waitingForProtected &&
            compactDriveHeader && driveBadge == .offline
    }

    var driveSyncActionTitle: String {
        if model.syncing { return L10n.tr("Обмен…") }
        return showsNetworkRetry ? L10n.tr("Повторить") : L10n.tr("Синхронизировать сейчас")
    }

    func driveStatusText(_ badge: SidebarSyncBadge) -> String {
        if model.syncFailed && !model.syncWaitingForNetwork { return model.syncSummary }
        if badge == .offline && showsNetworkRetry { return L10n.tr("Нет сети. Повторим автоматически") }
        return badge.accessibilityValue
    }

    private func connectionWarning(_ message: String) -> some View {
        Label {
            Text(message).foregroundStyle(.primary)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var googleConnectionStatus: some View {
        if let badge = driveBadge {
            Label {
                Text(driveStatusText(badge))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: badge.symbol).foregroundStyle(badge.color)
            }
            .help(model.syncSummary)
        } else if auth.signingIn || model.reconnectingGoogleDrive {
            Label(L10n.tr("Ожидаем подтверждение в браузере"), systemImage: "cloud").foregroundStyle(.secondary)
        } else if model.simpleDeviceDisconnected {
            connectionWarning(L10n.tr("Этот Mac отключён от синхронизации."))
        } else if model.temporaryStorage || auth.signInBlock != nil || auth.needsFreshSignIn {
            connectionWarning(L10n.tr("Не подключён"))
        } else if let recovery = model.googleRecoveryRequired {
            connectionWarning(googleRecoveryTitle(recovery))
        } else if auth.connected {
            Label(L10n.tr("Защищённая синхронизация"), systemImage: "lock.shield")
        } else {
            Label(L10n.tr("Не подключён"), systemImage: "cloud").foregroundStyle(.secondary)
        }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(L10n.tr("Запуск и запись"), help: [
                L10n.tr("При входе в систему Lenta запускается в строке меню без открытия истории. Автозапуск можно отключить отдельно на каждом Mac."),
                L10n.tr("Сохранять повторные копии отдельно") + ". " + L10n.tr("Если выключить, повторное копирование поднимет прежнюю карточку в начало истории. Если включить, появится ещё одна карточка.")
            ]) {
                LoginItemPreference().settingsRow(L10n.tr("Запускать Lenta при входе в систему"))
                SettingsSwitch(title: L10n.tr("Сохранять повторные копии отдельно"), isOn: $model.keepDuplicates)
            }
            SettingsCard(L10n.tr("Вид панели"), help: L10n.tr("Задержите указатель в выбранном углу, чтобы открыть ленту. Задержка помогает избежать случайных открытий.")) {
                SettingsSwitch(title: L10n.tr("Показывать левое меню"), isOn: Binding(
                    get: { !model.sidebarCollapsed }, set: { model.sidebarCollapsed = !$0 }
                ))
                Divider()
                SettingsSlider(title: L10n.tr("Высота панели"), formatted: Self.panelHeightLabel(model.panelPercent),
                               value: $model.panelPercent, range: 25...50) {
                    Button { model.resetPanelSize() } label: { Image(systemName: "arrow.counterclockwise") }
                        .help(L10n.tr("Размер по умолчанию")).accessibilityLabel(L10n.tr("Размер по умолчанию")).settingsRow(L10n.tr("Размер по умолчанию"))
                }
                Divider()
                HotCornerPreferences(model: model)
            }
            SettingsCard(L10n.tr("Внешний вид"), help: L10n.tr("Язык изменится после перезапуска. Тема применяется сразу.")) {
                PreferenceControl(title: L10n.tr("Тема")) {
                    ThemePreferences(theme: $model.theme)
                }
                PreferenceControl(title: L10n.tr("Язык интерфейса")) {
                    Picker(L10n.tr("Язык интерфейса"), selection: $model.interfaceLanguage) {
                        Text(L10n.tr("Системный")).tag("system")
                        ForEach(L10n.Language.allCases) { language in
                            Text(language.nativeName).tag(language.rawValue)
                        }
                    }.labelsHidden()
                }
                if model.interfaceLanguage != L10n.preferenceAtLaunch {
                    caption(L10n.tr("Перезапустите Lenta, чтобы применить язык."))
                    Button(L10n.tr("Перезапустить Lenta")) { model.pastePermission.restartApplication() }
                }
            }
            SettingsCard(L10n.tr("Автовставка"), help: [
                L10n.tr("Без разрешения на автовставку карточка всё равно копируется. Вставьте её вручную с помощью ⌘V.")
            ] + (PastePermission.usesScopedAccess ? [
                L10n.tr("В macOS откройте «Обход защиты системы и приложений» → + → Lenta → «Обойти защиту системы». Это разрешит Ленте управлять всеми приложениями."),
                L10n.tr("По умолчанию macOS предлагает «Только по запросу». Для автовставки без повторных запросов выберите «Всегда» только для нужного приложения.")
            ] : [])) {
                PastePreferencesView(permission: model.pastePermission, inspected: showPasteOptions)
            }
            if !model.historyOrder.isEmpty {
                let help = L10n.tr("Ручной порядок сохраняется при переключении сортировки. Новые записи появляются первыми.")
                SettingsCard(L10n.tr("История"), help: help) {
                    SettingsSwitch(title: L10n.tr("Показывать историю по новизне"), isOn: historyNewestFirst, hint: help)
                }
            }
        }
    }

    var historyNewestFirst: Binding<Bool> {
        Binding(get: { model.chronologicalSections.contains("История") }, set: { enabled in
            if enabled { model.resetHistoryOrder() }
            else { model.restoreManualOrder(in: "История") }
        })
    }

    static func panelHeightLabel(_ percent: Double) -> String {
        L10n.tr("{0}% экрана", arguments: [String(Int(percent.rounded()))])
    }

    @ViewBuilder private var recording: some View {
        Toggle(isOn: Binding(get: { !model.paused }, set: { if $0 == model.paused { model.toggleRecording() } })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.tr("Записывать историю"))
                if let deadline = model.pauseUntil {
                    caption(L10n.tr("Пауза до ") + deadline.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.locale)))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch)
        .help(L10n.tr("Пауза останавливает запись новых карточек. Скопированное во время паузы не попадёт в историю."))
        .accessibilityLabel(L10n.tr("Записывать историю"))
        .accessibilityHint(model.pauseUntil.map {
            L10n.tr("Пауза до ") + $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.locale))
        } ?? "")
        .settingsRow(L10n.tr("Записывать историю"))
        if model.clipboardAccessDenied {
            caption(L10n.tr("macOS запретила чтение буфера обмена. Разрешите его в настройках приватности."))
            Button(L10n.tr("Открыть разрешения macOS")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        if let failure = model.storageWarning ?? model.fatalError {
            Text(failure).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            Button(L10n.tr("Повторить сохранение на диск")) {
                Task { @MainActor in
                    if await model.retryStorage() { feedback(L10n.tr("Локальное хранилище доступно. Можно начать запись.")) }
                    else { feedback(model.fatalError ?? L10n.tr("Не удалось открыть хранилище."), error: true) }
                }
            }
        }
        if model.temporaryStorage {
            caption(L10n.tr("Временные записи исчезнут после выхода. Нажмите «Повторить сохранение на диск» после восстановления доступа к папке Lenta."))
        }
    }

    private var retentionHelp: String {
        L10n.tr("Срок отсчитывается от последнего использования. Избранное, закреплённые карточки и обычные коллекции защищены. Автоочистка удаляет карточки без корзины. Удаление передаётся при синхронизации.")
    }

    private var storage: some View {
        SettingsCard(L10n.tr("Хранение на этом Mac"), help: [
            retentionHelp,
            L10n.tr("Очистить историю сейчас") + " — " + L10n.tr("Удаление синхронизируется. На этом Mac записи останутся в корзине на 7 дней.")
        ]) {
            PreferenceControl(title: L10n.tr("Хранить историю")) {
                Picker(L10n.tr("Хранить историю"), selection: Binding(
                    get: { retention.pending?.days ?? model.retentionDays },
                    set: { days in
                        confirmCleanup = false
                        retention.select(days, for: model)
                    }
                )) {
                    Text(L10n.tr("Бессрочно")).tag(0); Text(L10n.tr("Сутки")).tag(1); Text(L10n.tr("Неделю")).tag(7)
                    Text(L10n.tr("Месяц")).tag(30); Text(L10n.tr("Три месяца")).tag(90); Text(L10n.tr("Год")).tag(365)
                }.labelsHidden()
            }
            Divider()
            PreferenceControl(title: L10n.tr("Лимит обычной истории")) {
                HistoryLimitPicker(model: model).labelsHidden().disabled(retention.pending != nil || confirmCleanup)
            }
            if let pending = retention.pending {
                Text(L10n.tr("Под удаление могут попасть записи этого Mac ({0}). Избранное и коллекции сохранятся.",
                             arguments: [String(pending.count)])).font(.callout).fixedSize(horizontal: false, vertical: true)
                caption(retentionHelp)
                PreferenceActions {
                    Button(L10n.tr("Сократить срок хранения"), role: .destructive) {
                        retention.confirm(pending, for: model)
                    }
                    Button(L10n.tr("Отмена")) { retention.cancel() }.keyboardShortcut(.cancelAction)
                }
            } else {
                Divider()
                if confirmCleanup {
                    caption(L10n.tr("Удалить всю обычную историю этого Mac? Избранное и коллекции сохранятся."))
                    caption(L10n.tr("Удаление синхронизируется. На этом Mac записи останутся в корзине на 7 дней."))
                    PreferenceActions {
                        Button(L10n.tr("Удалить историю"), role: .destructive) { model.requestPruneHistory(all: true); confirmCleanup = false }
                        Button(L10n.tr("Отмена")) { confirmCleanup = false }.keyboardShortcut(.cancelAction)
                    }
                } else {
                    PreferenceControl(title: L10n.tr("Обычные записи")) {
                        Button(L10n.tr("Очистить") + "…", role: .destructive) { confirmCleanup = true }
                            .foregroundStyle(.red).accessibilityLabel(L10n.tr("Очистить историю сейчас"))
                    }
                }
            }
            Divider()
            Button { storageSection = .history } label: {
                Label(L10n.tr("Место на диске и корзина…"), systemImage: "internaldrive")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(L10n.tr("Управление диском"))
            .settingsRow(L10n.tr("Управление диском"))
            if let status = model.cleanupStatus { caption(status) }
        }.onDisappear { retention.cancel(); confirmCleanup = false }
    }

    // The search index and the visible primary control must follow the same
    // account state, including transient states with no searchable action.
    private enum DriveAction {
        case signingIn, migrating, temporaryStorage, blocked(String), disconnected
        case recovery(GoogleOAuth.RecoveryScope), consent, join(String), sync, signIn, unavailable

        var searchRow: String? {
            switch self {
            case .disconnected: return L10n.tr("Подключиться снова")
            case .consent: return L10n.tr("Доверять этой папке")
            case .sync: return L10n.tr("Синхронизировать сейчас")
            case .signIn: return L10n.tr("Войти через Google")
            default: return nil
            }
        }
    }

    private var primaryDriveAction: DriveAction {
        if auth.signingIn || model.reconnectingGoogleDrive { return .signingIn }
        if model.changingDriveLocation { return .migrating }
        if model.temporaryStorage { return .temporaryStorage }
        if let block = auth.signInBlock { return .blocked(block.message) }
        if model.simpleDeviceDisconnected { return .disconnected }
        if let recovery = model.googleRecoveryRequired { return .recovery(recovery) }
        guard auth.connected else { return auth.configured ? .signIn : .unavailable }
        if model.sharedFolderNeedsConsent { return .consent }
        if let pending = model.pendingDriveLocation, pending.folderID != nil { return .join(pending.name) }
        return .sync
    }

    @ViewBuilder private var driveAction: some View {
        switch primaryDriveAction {
        case .signingIn:
            HStack {
                ProgressView().controlSize(.small)
                if auth.signingIn { Button(L10n.tr("Отменить вход")) { auth.cancelSignIn() } }
            }
        case .migrating:
            HStack {
                ProgressView().controlSize(.small)
                Button(L10n.tr("Отменить перенос")) { model.cancelDriveMigration() }.disabled(model.committingDriveLocation)
            }
        case .temporaryStorage:
            caption(L10n.tr("Вход в Google недоступен, пока Лента использует временное хранилище."))
        case .blocked(let message):
            caption(message)
        case .disconnected:
            Button {
                Task {
                    do { try await model.reconnectSimpleDevice() }
                    catch { feedback(error.localizedDescription, error: true) }
                }
            } label: { PreferenceActionLabel(title: L10n.tr("Подключиться снова")) }
                .buttonStyle(.borderedProminent).disabled(googleBusy).settingsRow(L10n.tr("Подключиться снова"))
        case .recovery(let recovery):
            caption(googleRecoveryInstructions(recovery))
            Button { reconnectGoogle() } label: { PreferenceActionLabel(title: L10n.tr("Восстановить доступ к Google Drive…")) }
                .buttonStyle(.borderedProminent).disabled(googleBusy || model.temporaryStorage)
        case .consent:
            Button(L10n.tr("Доверять этой папке")) { Task { await model.approveSharedFolder() } }
                .buttonStyle(.borderedProminent).disabled(googleBusy || model.temporaryStorage).settingsRow(L10n.tr("Доверять этой папке"))
        case .join(let name):
            Button { Task { await model.chooseDriveFolder(join: true) } } label: {
                PreferenceActionLabel(title: L10n.tr("Подключить «{0}» на этом Mac…", arguments: [name]))
            }.buttonStyle(.borderedProminent).disabled(googleBusy)
        case .sync:
            Button { Task { await model.synchronize() } } label: {
                PreferenceActionLabel(title: driveSyncActionTitle)
            }.buttonStyle(.borderedProminent).disabled(googleBusy).settingsRow(L10n.tr("Синхронизировать сейчас"))
        case .signIn:
            if auth.showPreviousAccountHint {
                caption(L10n.tr("Войдите снова в прежний Google-аккаунт. Локальная история сохранена."))
            } else {
                caption(L10n.tr("Лента отправит историю этого Mac на Google Drive. На других Mac для доступа к ней будет достаточно войти в тот же аккаунт Google."))
            }
            Button { connectGoogle() } label: { PreferenceActionLabel(title: L10n.tr("Войти через Google")) }
                .buttonStyle(.borderedProminent).disabled(googleBusy || model.temporaryStorage).settingsRow(L10n.tr("Войти через Google"))
        case .unavailable:
            Link(destination: URL(string: "https://github.com/tsenilov/lenta/releases/latest")!) {
                PreferenceActionLabel(title: L10n.tr("Для входа через Google установите официальную версию Ленты."))
            }
        }
    }

    private var trustWarning: some View {
        caption(L10n.tr("Сверяйте коды на обоих Mac. Старые версии могут выдавать ключи автоматически."))
    }

    private func pairingControls(_ review: AppModel.PairingReview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.tr("Код этого Mac")).font(.caption).foregroundStyle(.secondary)
            Text(AppModel.PairingReview.code(review.ownID)).font(.body.monospaced()).textSelection(.enabled)
            if !review.pending.isEmpty {
                ForEach(review.pending, id: \.self) { peer in
                    VStack(alignment: .leading, spacing: 4) {
                        Divider()
                        Text(AppModel.PairingReview.code(peer)).font(.body.monospaced()).textSelection(.enabled)
                        Button(L10n.tr("Разрешить доступ к истории")) {
                            let alert = NSAlert()
                            alert.messageText = L10n.tr("Разрешить доступ к истории")
                            alert.informativeText = AppModel.PairingReview.code(peer) + "\n\n" +
                                L10n.tr("Сверяйте коды на обоих Mac. Старые версии могут выдавать ключи автоматически.")
                            alert.addButton(withTitle: L10n.tr("Отмена"))
                            alert.addButton(withTitle: L10n.tr("Разрешить доступ к истории"))
                            if alert.runModal() == .alertSecondButtonReturn {
                                Task { await model.approvePeer(peer, review: review) }
                            }
                        }.disabled(googleBusy || model.temporaryStorage)
                    }
                }
            }
        }
    }

    private var sharedControls: some View {
        Group {
            Toggle(isOn: Binding(get: { model.sharesSettings }, set: model.setSharesSettings)) {
                Text(L10n.tr("Синхронизировать настройки"))
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel(L10n.tr("Синхронизировать настройки"))
            .accessibilityHint(model.sharesSettings ? "" : L10n.tr("Настройки этого Mac не передаются другим устройствам."))
            .accessibilityIdentifier("lenta.settings.shared")
            .settingsRow(L10n.tr("Синхронизировать настройки"))
            if let error = model.settingsSyncError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var deviceName: some View {
        TextField(L10n.tr("Имя этого Mac"), text: $deviceNameDraft)
            .textFieldStyle(.roundedBorder).accessibilityLabel(L10n.tr("Имя этого Mac"))
            .onSubmit { if canSaveName { saveName() } }
    }

    private var canSaveName: Bool {
        !googleBusy && !model.simpleDeviceDisconnected && !model.sharedFolderNeedsConsent &&
            deviceNameDraft != model.deviceName && !deviceNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveName() {
        do {
            try model.saveDeviceName(deviceNameDraft)
            deviceNameDraft = model.deviceName
            if model.canUseGoogleDrive { Task { await model.synchronize() } }
        } catch { feedback(error.localizedDescription, error: true) }
    }

    private var canConfigureDrive: Bool {
        model.canUseGoogleDrive || (!auth.connected && auth.configured)
    }

    private var nameEditor: some View {
        SettingsCard(L10n.tr("Имя этого Mac")) {
            if model.simpleDeviceDisconnected {
                Text(verbatim: model.deviceName)
                    .fixedSize(horizontal: false, vertical: true)
                    .privacySensitive()
            } else {
                HStack(spacing: 10) {
                    deviceName
                    Button(L10n.tr("Сохранить"), action: saveName)
                        .fixedSize().disabled(!canSaveName)
                        .accessibilityLabel(L10n.tr("Сохранить имя Mac"))
                        .settingsRow(L10n.tr("Сохранить имя Mac"))
                }.disabled(auth.signingIn || model.reconnectingGoogleDrive)
            }
        }
    }

    private var inlineFolder: Bool {
        auth.connected && model.canUseGoogleDrive && model.syncEnrollment == .simple &&
            model.driveLocation.folderID == nil && model.pendingDriveLocation?.folderID == nil
    }

    private var driveDetails: some View {
        SettingsCard(L10n.tr("Папка Google Drive"), help: model.syncEnrollment == .simple
                     ? L10n.tr("По умолчанию — скрытая служебная папка, вне «Моего диска».")
                     : L10n.tr("Выберите папку в браузере. Lenta запросит доступ к выбранной папке, скопирует свои файлы и проверит перенос. Исходное хранилище не удаляется. На остальных Mac нужна Lenta 0.3.0 и выбор той же папки; перед переносом закройте Lenta на них.")) {
            if model.canUseGoogleDrive {
                Label(model.driveLocation.name, systemImage: model.driveLocation.folderID == nil ? "folder.badge.gearshape" : "folder")
                    .fixedSize(horizontal: false, vertical: true)
                if let id = model.driveLocation.folderID, let url = URL(string: "https://drive.google.com/drive/folders/\(id)") {
                    Link(L10n.tr("Открыть папку в Google Drive"), destination: url)
                        .disabled(!canConfigureDrive || model.simpleDeviceDisconnected)
                }
                if model.syncEnrollment == .simple {
                    caption(L10n.tr("Обычная синхронизация использует личное хранилище Google Drive."))
                } else {
                    Button { Task { await model.chooseDriveFolder() } } label: {
                        PreferenceActionLabel(title: L10n.tr("Синхронизировать конкретную папку…"))
                    }.disabled(googleBusy || model.simpleDeviceDisconnected).settingsRow(L10n.tr("Синхронизировать конкретную папку…"))
                }
                if model.pendingDriveLocation?.folderID != nil && !model.sharedFolderNeedsConsent && !model.simpleDeviceDisconnected {
                    Button(L10n.tr("Синхронизировать сейчас")) { Task { await model.synchronize() } }.disabled(googleBusy)
                }
            } else {
                caption(L10n.tr("По умолчанию — скрытая служебная папка, вне «Моего диска»."))
                Button { connectGoogle(selectFolder: true) } label: { PreferenceActionLabel(title: L10n.tr("Подключить с выбором папки…")) }
                    .disabled(!canConfigureDrive || googleBusy || model.temporaryStorage || model.simpleDeviceDisconnected)
                    .settingsRow(L10n.tr("Подключить с выбором папки…"))
            }
            if auth.connected, model.syncEnrollment == .legacy, !model.sharedFolderNeedsConsent, model.pairingReview == nil { trustWarning }
        }
    }

    private var compactDriveHeader: Bool {
        guard auth.connected, !auth.signingIn, !model.reconnectingGoogleDrive, !model.changingDriveLocation,
              !model.temporaryStorage, auth.signInBlock == nil else { return false }
        if model.simpleDeviceDisconnected { return true }
        return driveBadge != nil && !model.syncFailed && !model.sharedFolderNeedsConsent &&
            model.pendingDriveLocation?.folderID == nil && model.deviceTrustNotice == nil &&
            model.pairingReview == nil && model.journalWarning == nil && model.migrationStatus.isEmpty
    }

    private var drivePreferences: some View {
        SettingsCard("Google Drive", help: [
            L10n.tr("В ленте: «История» — текущий Mac, «Избранное» — общее, ниже — остальные Mac с их историей. Обмен каждые 20–300 секунд, пока Lenta работает. Без интернета записи сохраняются локально и передаются после подключения."),
            model.syncEnrollment == .legacy ? L10n.tr("Подтвердите обмен ключами на обоих Mac.") : L10n.tr("Отключение не удаляет локальную историю.")
        ]) {
            let compact = compactDriveHeader
            if compact {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        googleConnectionStatus.fixedSize()
                        Spacer(minLength: 10)
                        driveAction.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        googleConnectionStatus
                        driveAction
                    }
                }
            } else {
                googleConnectionStatus
            }
            if auth.connected && !model.simpleDeviceDisconnected {
                if let notice = model.deviceTrustNotice {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if model.sharedFolderNeedsConsent { trustWarning }
                if model.syncEnrollment == .legacy, let review = model.pairingReview {
                    if review.pending.isEmpty {
                        pairingControls(review).settingsRow(L10n.tr("Код этого Mac"))
                    } else {
                        trustWarning
                        pairingControls(review)
                    }
                }
                if let warning = model.journalWarning {
                    Label(warning, systemImage: "externaldrive.badge.exclamationmark")
                        .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if !model.migrationStatus.isEmpty { Text(model.migrationStatus).font(.caption).textSelection(.enabled) }
            }
            if !compact { driveAction }
            if auth.connected && !auth.signingIn && !model.reconnectingGoogleDrive { Divider() }
            if inlineFolder {
                Label(model.driveLocation.name, systemImage: "folder.badge.gearshape")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .help(L10n.tr("Обычная синхронизация использует личное хранилище Google Drive."))
                    .settingsRow(L10n.tr("Папка Google Drive"))
            }
            if auth.connected && !auth.signingIn && !model.reconnectingGoogleDrive {
                PreferenceActions {
                    if model.canUseGoogleDrive && !model.simpleDeviceDisconnected {
                        Button { reconnectGoogle() } label: { PreferenceActionLabel(title: L10n.tr("Переподключить Google Drive…")) }
                            .disabled(googleBusy || model.temporaryStorage).settingsRow(L10n.tr("Переподключить Google Drive…"))
                    }
                    googleDisconnectButton.settingsRow(L10n.tr("Выйти из Google"))
                }
            }
        }
    }

    private var synchronization: some View {
        VStack(alignment: .leading, spacing: 16) {
            drivePreferences
            SyncDevicePreferences(model: model, busy: googleBusy, jump: jump,
                                  connected: auth.connected, driveBadge: driveBadge,
                                  nameEditor: nameEditor, sharedControls: sharedControls)
                .id(auth.generation)
            if !inlineFolder { driveDetails }
        }
    }

    private var deviceStorage: some View {
        SettingsCard(L10n.tr("Хранилище устройств"), help: L10n.tr("Скрытие меняет только меню этого Mac. Оно не удаляет историю и не отзывает доступ другого устройства. Чтобы остановить обмен на старом Mac, отключите там Google Drive.")) {
            let devices = model.deviceStorage
            ForEach(devices) { device in
                if device.id != devices.first?.id { Divider() }
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer").foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.name).help(device.name)
                        let count = L10n.tr("{0} зап.", arguments: [String(describing: device.count)])
                        let size = String(format: L10n.tr("%.2f МБ"), locale: L10n.locale, Double(device.bytes) / 1_000_000)
                        Text(count + " · " + size).monospacedDigit().font(.callout).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if device.id != model.deviceID {
                        let action = device.hidden ? L10n.tr("Вернуть в боковое меню") : L10n.tr("Скрыть из бокового меню")
                        Button {
                            do { try model.setDeviceHidden(device.id,hidden:!device.hidden) } catch { feedback(error.localizedDescription,error:true) }
                        } label: { Image(systemName:device.hidden ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless).accessibilityLabel(action + " · " + device.name).help(action)
                    }
                }
            }
        }
    }

    private var googleDisconnectButton: some View {
        Button(L10n.tr("Выйти из Google")) { confirmingLocalDisconnect = true }
            .disabled(googleBusy)
            .alert(L10n.tr("Отключить «{0}»?", arguments: ["Google Drive"]), isPresented: $confirmingLocalDisconnect) {
                Button(L10n.tr("Отмена"), role: .cancel) {}
                Button(L10n.tr("Выйти из Google"), role: .destructive) {
                    do {
                        try model.disconnectGoogleDrive()
                        feedback(L10n.tr("Google Drive отключён. История сохранена на этом Mac."))
                    } catch { feedback(error.localizedDescription, error: true) }
                }
            } message: { Text(L10n.tr("Отключение не удаляет локальную историю.")) }
    }

    @ViewBuilder private var privacy: some View {
        SettingsCard(L10n.tr("Запись истории"), help: L10n.tr("Пауза останавливает запись новых карточек. Скопированное во время паузы не попадёт в историю.")) {
            recording
            Divider()
            SettingsSwitch(title: L10n.tr("Пропускать ключи и токены известных форматов"), isOn: $model.skipClipboardSecrets)
                .help(L10n.tr("Если в тексте найдено совпадение, вся копия останется вне истории. При ошибке выключите фильтр и скопируйте заново."))
        }
        SettingsCard(L10n.tr("Исключённые приложения"), help: [
            L10n.tr("Приложения из списка не добавляют записи в историю. Уже сохранённые карточки остаются."),
            L10n.tr("Источник определяется по активному приложению. При быстрой смене окон некоторые копии могут быть пропущены."),
            L10n.tr("Копии с пометкой «скрытые» или «временные» не записываются. Lenta может не распознать пароль. Добавьте нужные приложения в исключения вручную.")
        ]) {
            ExcludedApplicationsView(value: $model.excludedApps, changed: { model.saveExcludedApps() })
        }
        OCRPreferencesView(index: model.textIndex, schedule: { model.textIndex.schedule(model.library.visible) })
        spotlight
    }

    private var spotlight: some View {
        SettingsCard(L10n.tr("Поиск Spotlight"), help: L10n.tr("Spotlight ищет по названиям, фрагментам текста и ссылкам, а при включённом OCR — и по тексту на изображениях. В «Избранное» входят карточки со всех устройств. При выключении Лента запрашивает удаление своих записей из Spotlight.")) {
            // Choose the scope before consent, including when a previous choice was saved.
            PreferenceControl(title: L10n.tr("Область индексации")) {
                Menu {
                    ForEach(SpotlightScope.allCases, id: \.self) { scope in
                        Button { model.spotlightScope = scope } label: {
                            if model.spotlightScope == scope {
                                Label(spotlightScopeTitle(scope), systemImage: "checkmark")
                            } else {
                                Text(spotlightScopeTitle(scope))
                            }
                        }
                    }
                } label: {
                    Text(spotlightScopeTitle(model.spotlightScope))
                }
                .accessibilityLabel(L10n.tr("Область индексации"))
                .accessibilityValue(spotlightScopeTitle(model.spotlightScope))
            }.disabled(!model.spotlightSupported)
            Divider()
            SettingsSwitch(title: L10n.tr("Показывать историю в Spotlight"), isOn: $model.spotlightEnabled)
                .disabled(!model.spotlightEnabled && (!model.spotlightSupported || !model.spotlightHistoryReady))
            if !model.spotlightSupported {
                caption(L10n.tr("Spotlight недоступен на этом Mac."))
            } else if !model.spotlightHistoryReady {
                caption(L10n.tr("Поиск Spotlight приостановлен до восстановления истории."))
            } else {
                caption(L10n.tr("Индекс хранится на этом Mac."))
            }
            if let status = model.spotlightStatus {
                if model.spotlightCanRetry {
                    Label {
                        Text(status).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.callout)
                } else {
                    caption(status)
                }
            }
            if model.spotlightCanRetry {
                Button(L10n.tr("Повторить")) { model.retrySpotlight() }
                    .settingsRow(L10n.tr("Повторить"))
            }
        }
    }

    private func spotlightScopeTitle(_ scope: SpotlightScope) -> String {
        switch scope {
        case .local: return L10n.tr("Этот Mac")
        case .favorites: return L10n.tr("Избранное")
        case .allDevices: return L10n.tr("Все устройства")
        }
    }

    private func pageIcon(_ page: Page) -> String {
        switch page { case .general: return "slider.horizontal.3"; case .sync: return "arrow.triangle.2.circlepath"; case .privacy: return "hand.raised"; case .mouse: return "computermouse"; case .keyboard: return "keyboard"; case .data: return "externaldrive"; case .updates: return "arrow.down.circle" }
    }
    private var shortcutHelp: String {
        L10n.tr("Выберите сочетание и нажмите новые клавиши. Для группы 1–9 задайте сочетание с цифрой 1.")
    }

    private var keyboard: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(L10n.tr("В любом приложении"), help: [
                shortcutHelp,
                ShortcutAction.queueNext.title + ". " + L10n.tr("Повторное нажатие вставляет следующую карточку от новых к старым.")
            ]) {
                shortcutRows(ShortcutAction.allCases.filter { $0.global })
            }
            #if LENTA_DICTATION
            DictationSettings()
            #endif
            SettingsCard(L10n.tr("В открытой ленте"), help:
                L10n.tr("Нажмите сочетание и введите новое. Для слотов настройте модификаторы с цифрой 1 — они применятся ко всем 1–9. В умной коллекции Esc сначала снимает выделение или очищает поиск. Пробел в строке поиска остаётся пробелом.")
            ) {
                shortcutRows([.search, .preview, .sidebar], title: L10n.tr("Поиск и просмотр"))
                Divider()
                shortcutRows([.paste, .plainPaste, .slots, .plainSlots], title: L10n.tr("Вставка"))
            }
        }
    }

    @ViewBuilder private func shortcutRows(_ actions: [ShortcutAction], title: String? = nil) -> some View {
        if let title {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
        }
        ForEach(actions, id: \.self) { action in
            let binding = model.shortcuts.binding(action)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(action.title).fixedSize(horizontal: false, vertical: true)
                        .help(action == .queueNext ? L10n.tr("Повторное нажатие вставляет следующую карточку от новых к старым.") : action.title)
                    Spacer(minLength: 6)
                    if binding.code != action.initial.code || binding.modifiers != action.initial.modifiers {
                        Button {
                            do { try model.shortcuts.reset(action); keyboardError = nil }
                            catch { keyboardError = (action, error.localizedDescription) }
                        } label: { Image(systemName: "arrow.counterclockwise") }
                        .help(L10n.tr("По умолчанию") + " · " + action.initial.title)
                        .accessibilityLabel(L10n.tr("Сбросить") + " · " + action.title)
                        .buttonStyle(.plain)
                    }
                    ShortcutRecorder(value: binding) { value in
                        do { try model.shortcuts.set(value, for: action); keyboardError = nil }
                        catch { keyboardError = (action, error.localizedDescription) }
                    }.frame(width: 112, height: 25).accessibilityLabel(action.title)
                        .accessibilityValue(binding.title)
                        .help(shortcutHelp)
                }
                if let keyboardError, keyboardError.action == action {
                    Label(keyboardError.message, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }.settingsRow(action.title)
        }
    }

    private func reconnectGoogle() {
        guard auth.configured, !googleBusy, !model.temporaryStorage else { return }
        jump = nil
        page = .sync
        message = ""
        Task {
            do {
                try await model.reconnectGoogleDrive()
                guard model.googleRecoveryRequired == nil, !model.syncWaitingForNetwork, !model.simpleDeviceDisconnected else { return }
                if model.syncFailed {
                    if let error = model.error { feedback(error, error: true) }
                } else { feedback(L10n.tr("Доступ к Google Drive восстановлен.")) }
            } catch is CancellationError {
                feedback(L10n.tr("Вход отменён или истекло время ожидания."), error: true)
            } catch { feedback(error.localizedDescription, error: true) }
        }
    }

    private func connectGoogle(selectFolder: Bool = false) {
        guard auth.configured, !googleBusy, !model.temporaryStorage else { return }
        do { try model.saveDeviceName(deviceNameDraft) }
        catch {
            reveal(SettingsDestination(page: .sync, heading: L10n.tr("Имя этого Mac"), label: L10n.tr("Имя этого Mac")))
            feedback(error.localizedDescription, error: true)
            return
        }
        message = ""
        model.migrationStatus = ""
        model.onboardingDriveFolder = selectFolder
        Task {
            defer { model.onboardingDriveFolder = false }
            do {
                if selectFolder {
                    try await auth.signIn()
                    let selection = await model.chooseDriveFolder()
                    let selected = selection == .selected
                    let status = model.migrationStatus
                    do {
                        if try model.disconnectIfFirstFolderUnselected(selection) {
                            let disconnected = L10n.tr("Папка не выбрана. Google отключён, локальная история сохранена.")
                            feedback([selection.failureMessage, disconnected].compactMap { $0 }.joined(separator: "\n"), error: true)
                            return
                        }
                    } catch {
                        feedback([selection.failureMessage, error.localizedDescription].compactMap { $0 }.joined(separator: "\n"), error: true)
                        return
                    }
                    model.onboardingDriveFolder = false
                    feedback(selection.failureMessage ?? status, error: !selected)
                    await model.synchronize()
                } else {
                    try await auth.signIn()
                    await model.finishGoogleSignIn()
                    if !model.syncFailed && !model.syncWaitingForNetwork && !model.simpleDeviceDisconnected && model.error == nil {
                        feedback(L10n.tr("Google Drive подключён."))
                    }
                }
            }
            catch { feedback(error.localizedDescription, error: true) }
        }
    }
    private func feedback(_ value: String, error: Bool = false) { message = value; isError = error }
    private func caption(_ value: String) -> some View {
        Text(value).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

}


/// Use the full row when the localized caption and control fit, or stack the two.
struct PreferenceControl<Control: View>: View {
    let title: String
    @ViewBuilder var control: () -> Control

    var body: some View {
        PreferenceControlLayout(title: title, control: control).settingsRow(title)
    }
}

/// Dynamic app names are display labels only and must not become search destinations.
struct PreferenceControlLayout<Control: View>: View {
    let title: String
    @ViewBuilder var control: () -> Control

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Text(title).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
                    .frame(minWidth: 86, idealWidth: 92, maxWidth: .infinity, alignment: .leading)
                control().fixedSize()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
                control().frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Keep action labels readable when localized buttons no longer fit one row.
struct PreferenceActions<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content() }.fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 8) { content() }.controlSize(.small).fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) { content() }
        }
    }
}

/// Allow an individual long action to wrap when even a vertical row is narrow.
struct PreferenceActionLabel: View {
    let title: String
    var body: some View {
        Text(title).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
    }
}

/// Keep the draft out of AppModel. Setting retentionDays persists the new policy and starts cleanup.
struct RetentionSelection {
    struct Proposal: Equatable {
        let id = UUID()
        let days: Int
        let count: Int
    }
    private(set) var pending: Proposal?

    @MainActor mutating func select(_ days: Int, for model: AppModel) {
        let count = model.retentionImpact(days: days)
        pending = count > 0 ? Proposal(days: days, count: count) : nil
        if pending == nil && days != model.retentionDays { model.retentionDays = days }
    }

    mutating func cancel() { pending = nil }

    @MainActor mutating func confirm(_ proposal: Proposal, for model: AppModel) {
        guard pending == proposal else { return }
        // A sync or edit may have increased the estimate since the picker changed.
        let count = model.retentionImpact(days: proposal.days)
        if count > proposal.count {
            pending = Proposal(days: proposal.days, count: count)
        } else {
            pending = nil
            model.retentionDays = proposal.days
        }
    }
}
