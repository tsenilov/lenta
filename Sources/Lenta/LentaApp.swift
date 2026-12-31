import AppKit
import Combine
import SwiftUI
import LentaCore
import UniformTypeIdentifiers
import Darwin
import PDFKit
import ImageIO
import ServiceManagement

@main @MainActor enum LentaApp {
    static func main() {
        #if LENTA_DICTATION
        if CommandLine.arguments == [CommandLine.arguments[0], "--dictation-key"] {
            exit(DictationKeyHelper.run())
        }
        #endif
        // An isolated recognizer. Never initialize application state in this process.
        if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--local-fast-ocr" {
            Task.detached { await LocalOCR.runFastHelper() }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--smoke-test-output"), AppDelegate.smokeOutput == nil {
            fputs("LENTA_SMOKE_REQUIRES_DISPOSABLE_PROFILE\n", stderr)
            Darwin.exit(1)
        }
        // AppKit owns every window. An empty SwiftUI Settings scene still creates
        // a second, blank system window and a competing Settings command.
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor enum PanelSearchPreview {
    static func available(_ shortcuts: KeyboardShortcuts) -> Bool {
        !ShortcutAction.allCases.contains { action in
            let key = shortcuts.binding(action)
            return action != .preview && key.code == QuickCommand.previewKey.code && key.flags == .command
        }
    }

    static func handle(_ event: NSEvent, editor: NSTextView, model: AppModel) -> Bool {
        guard QuickCommand.previewKey.matches(event), available(model.shortcuts),
              !editor.hasMarkedText() else { return false }
        guard !event.isARepeat, SearchEditor.isCurrent(editor, query: model.query), !model.searching,
              let selected = model.focusedClip, let current = model.replica.clips[selected.id],
              !current.deleted, current.content != nil, current.content?.stamp == selected.content?.stamp else { return true }
        model.previewRequested?(current, model.highlightQuery(for: current))
        return true
    }
}

// Only the relative-date leaf observes window visibility. Its hosting view
// sits inside a native card and cannot inherit the outer SwiftUI environment.
@MainActor final class ClipboardPanelState: ObservableObject {
    private(set) var privacyGeneration: UInt64 = 0
    @Published private(set) var isVisible = false

    func invalidateReturns() { privacyGeneration &+= 1 }

    struct PreviewRequest {
        let id: UUID
        let generation: UInt64?

        @MainActor func canPresent(in panel: ClipboardPanelState?) -> Bool {
            panel?.isVisible != false && panel?.privacyGeneration == generation
        }
    }

    let dates = CardDateClock()

    func setVisible(_ value: Bool) {
        guard isVisible != value else { return }
        isVisible = value
        dates.setRunning(value)
    }
}

// One clock per panel. Keep the same text view mounted across orderOut/orderFront.
@MainActor final class CardDateClock: ObservableObject {
    @Published private(set) var now = Date()
    private var timer: Timer?
    var running: Bool { timer != nil }
    private let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = L10n.locale
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .named
        return formatter
    }()

    func label(_ date: Date) -> String {
        if abs(date.timeIntervalSince(now)) < 60 {
            return formatter.localizedString(fromTimeInterval: 0)
        }
        return formatter.localizedString(for: date, relativeTo: now)
    }

    func setRunning(_ value: Bool) {
        guard value != running else { return }
        guard value else { timer?.invalidate(); timer = nil; return }
        // Preserve the last label for the opening frame, then catch up once.
        let source = Timer(fire: Date().addingTimeInterval(0.15), interval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.running { self.now = Date() }
            }
        }
        source.tolerance = 0.1
        timer = source
        RunLoop.main.add(source, forMode: .common)
    }

    deinit { timer?.invalidate() }
}

private struct CardRelativeDate: View {
    @ObservedObject var clock: CardDateClock
    let date: Date

    var body: some View { Text(verbatim: clock.label(date)) }
}

final class ClipboardPanel: NSPanel {
    let panelState = ClipboardPanelState()

    override func orderFront(_ sender: Any?) {
        panelState.setVisible(true)
        super.orderFront(sender)
        panelState.setVisible(isVisible)
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        panelState.setVisible(true)
        super.makeKeyAndOrderFront(sender)
        panelState.setVisible(isVisible)
    }

    var searchFocused = false

    func hideForPrivacy() {
        // A drag cancellation can arrive after the panel has already been hidden.
        panelState.invalidateReturns()
        orderOut(nil)
    }

    private var restoringSelection: Task<Void, Never>?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func orderOut(_ sender: Any?) {
        restoringSelection?.cancel()
        restoringSelection = nil
        super.orderOut(sender)
        panelState.setVisible(isVisible)
    }

    func restoreSearchSelection(_ range: NSRange, query: String) {
        restoringSelection?.cancel()
        // SwiftUI can install its field editor after the panel becomes key.
        // Limit retries to the opening frames and never replace marked input.
        restoringSelection = Task { @MainActor [weak self] in
            for attempt in 0..<6 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(16)) }
                guard !Task.isCancelled, let self, self.isVisible else { return }
                guard self.isKeyWindow, self.searchFocused, let editor = self.firstResponder as? NSTextView else { continue }
                guard !editor.hasMarkedText(), editor.string == query,
                      range.location != NSNotFound, NSMaxRange(range) <= editor.string.utf16.count else { return }
                editor.setSelectedRange(range)
                editor.scrollRangeToVisible(range)
                return
            }
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    // A bare SwiftPM executable has no update channel.
    private let updateChannelEnabled = Bundle.main.object(forInfoDictionaryKey: "LentaUpdatesEnabled") as? Bool == true
    lazy var model: AppModel = {
        if let output = Self.smokeOutput {
            return AppModel(testDirectory: output.deletingLastPathComponent().appendingPathComponent("smoke-storage"),
                            pasteboard: .withUniqueName(), deviceID: "launch-smoke-test", deferHistory: true,
                            updateChannelEnabled: updateChannelEnabled)
        }
        let synchronousProbe = CommandLine.arguments.contains {
            ["--verify-preserved-clip", "--exercise-update-to", "--verify-installation"].contains($0)
        }
        return AppModel(deferHistory: !synchronousProbe, updateChannelEnabled: updateChannelEnabled)
    }()
    private var statusItem: NSStatusItem!
    private var panel: ClipboardPanel!
    private var settingsWindow: NSWindow?
    private var previousApp: NSRunningApplication? {
        didSet {
            pasteTargetGeneration = UUID()
            model.pastePermission.setTarget(previousApp)
            previousWindow = previousApp.flatMap { PasteWindow.focused(in: $0.processIdentifier) }
        }
    }
    private var pasteTargetGeneration = UUID()
    private var previousWindow: PasteWindow?
    private let cornerMonitor = HotCornerMonitor()
    private let hotKey = HotKey()
    private let favoritesHotKey = HotKey(id: 2)
    private let pauseHotKey = HotKey(id: 3)
    private let quickSearchHotKey = HotKey(id: 5)
    private lazy var quickSearch = QuickSearchPanel()
    private var recordingObservation: AnyCancellable?
    private var wheelMenuObservation: AnyCancellable?
    private let sequenceHotKey = HotKey(id: 4)
    private var sequenceDeliveryInFlight = false
    private let previewController = QuickPreviewController()
    private let spotlightNavigation = SpotlightNavigation()
    private var localKeys: Any?
    private var globalMouse: Any?
    private var pasteTask: Task<Void, Never>?
    private let pasteNotice = ManualPasteNotice()
    private var lastExternalApp: NSRunningApplication?
    private var updateExercise: UpdateExercise?
    private var waitedForPreviousInstance = false

    fileprivate static let smokeOutput: URL? = {
        guard CommandLine.arguments.contains("--smoke-test-output") else { return nil }
        return SmokeProfile.claim(arguments: CommandLine.arguments)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !waitedForPreviousInstance,
           let index = CommandLine.arguments.firstIndex(of: "--wait-for-process"), CommandLine.arguments.indices.contains(index + 1),
           let pid = Int32(CommandLine.arguments[index + 1]), pid != ProcessInfo.processInfo.processIdentifier,
           let previous = NSRunningApplication(processIdentifier: pid), !previous.isTerminated {
            waitedForPreviousInstance = true
            Task { @MainActor in
                for _ in 0..<100 {
                    if previous.isTerminated { break }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                if !previous.isTerminated { model.error = L10n.tr("Старая Lenta ещё работает. Завершите её через строку меню, чтобы освободить горячую клавишу.") }
                applicationDidFinishLaunching(notification)
            }
            return
        }
        if CommandLine.arguments.contains("--permission-probe") {
            if let bytes = try? JSONEncoder().encode(PastePermission.Snapshot.read()), let text = String(data: bytes, encoding: .utf8) { print(text); Darwin.exit(0) }
            Darwin.exit(1)
        }
        if CommandLine.arguments.contains("--verify-paste-to") {
            Task { @MainActor in
                do {
                    try await PasteProbe.run(arguments: CommandLine.arguments)
                    Darwin.exit(0)
                } catch {
                    fputs("LENTA_PASTE_PROBE_FAILED: \(Diagnostic.errorCodes(error))\n", stderr)
                    Darwin.exit(1)
                }
            }
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--verify-preserved-clip") {
            guard UpdateExercise.hasPrivateProfile(), CommandLine.arguments.indices.contains(index + 1),
                  let id = UUID(uuidString: CommandLine.arguments[index + 1]),
                  let clip = model.replica.clips[id], clip.isFavorite,
                  clip.content?.value.text == "Lenta update preservation smoke" else { Darwin.exit(1) }
            print("LENTA_UPDATE_HISTORY_PRESERVED"); Darwin.exit(0)
        }
        if !updateChannelEnabled && (CommandLine.arguments.contains("--exercise-update-to") ||
                                    CommandLine.arguments.contains("--verify-update-feed")) {
            fputs("Lenta update checks are disabled in this build.\n", stderr)
            Darwin.exit(1)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--exercise-update-to") {
            guard CommandLine.arguments.indices.contains(index + 2),
                  CommandLine.arguments.contains("--verify-download-only") else { Darwin.exit(1) }
            let expected = CommandLine.arguments[index + 1]
            let output = URL(fileURLWithPath: CommandLine.arguments[index + 2])
            guard UpdateExercise.hasPrivateProfile(output: output), ReleaseVersion(expected) != nil,
                  model.updates.currentVersion != expected else {
                fputs("LENTA_UPDATE_PROBE_REQUIRES_DISPOSABLE_PROFILE\n", stderr)
                Darwin.exit(1)
            }
            if let seed = CommandLine.arguments.firstIndex(of: "--exercise-update-seed"),
               CommandLine.arguments.indices.contains(seed + 1), let id = UUID(uuidString: CommandLine.arguments[seed + 1]) {
                model.change(.insert(ClipContent(kind: .text, text: "Lenta update preservation smoke", source: "CI", deviceName: "CI", fingerprint: id.uuidString)), clip: id)
                model.change(.favorite(true), clip: id)
            }
            updateExercise = UpdateExercise(service: model.updates, expected: expected, output: output)
            updateExercise?.start(); return
        }
        if CommandLine.arguments.contains("--verify-update-feed") {
            Task { @MainActor in
                do {
                    try await AppUpdateService(channelEnabled: updateChannelEnabled).verifyLiveFeed()
                    print("LENTA_UPDATE_FEED_OK: public GitHub appcast parsed by Sparkle")
                    Darwin.exit(0)
                } catch {
                    fputs("LENTA_UPDATE_FEED_FAILED: \(Diagnostic.errorCodes(error))\n", stderr)
                    Darwin.exit(1)
                }
            }
            return
        }
        if CommandLine.arguments.contains("--verify-installation") {
            do {
                guard model.fatalError == nil, !model.temporaryStorage else { throw LentaError.message("Local storage unavailable") }
                guard updateChannelEnabled,
                      let publicKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
                      Data(base64Encoded: publicKey)?.count == 32,
                      Bundle.main.bundleIdentifier == "org.lenta.clipboard",
                      Bundle.main.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool == true,
                      Bundle.main.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool == true,
                      Bundle.main.object(forInfoDictionaryKey: "SURequireFeedBundleIdentifier") as? Bool == true,
                      Bundle.main.object(forInfoDictionaryKey: "SUSignedFeedFailureExpirationInterval") as? Double == 0,
                      Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool == false,
                      Bundle.main.object(forInfoDictionaryKey: PasteProbe.bundleFlag) == nil,
                      Bundle.main.url(forResource: "GitHubUpdates", withExtension: "json") == nil,
                      let desktopClient = Bundle.main.url(forResource: "GoogleOAuth", withExtension: "json"),
                      GoogleOAuth(loadSavedCredentials: false, bundledClientURL: desktopClient).configured,
                      model.auth.configured else {
                    throw LentaError.message("Unexpected account or update configuration in the public build")
                }
                try model.updates.verifyPackagedConfiguration()
                print("LENTA_INSTALLATION_OK: local storage, Google desktop sign-in, public GitHub updates and Sparkle signing configuration")
                Darwin.exit(0)
            } catch {
                fputs("LENTA_INSTALLATION_FAILED: \(Diagnostic.errorCodes(error))\n", stderr)
                Darwin.exit(1)
            }
        }
        DispatchQueue.global(qos: .utility).async { DragExportFile.resumeExpiry() }
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = LentaBrand.menuImage
        statusItem.button?.toolTip = L10n.tr("Открываем историю…")
        // The launch Apple event is only available before the asynchronous history load.
        let launchedAtLogin = LoginItemLaunch.isLoginItem(NSAppleEventManager.shared().currentAppleEvent)
        model.beginStartupObservation()
        Task { @MainActor in
            await model.openInitialHistory()
            guard !finishingTermination else { return }
            finishLaunching(launchedAtLogin: launchedAtLogin)
        }
    }

    private func finishLaunching(launchedAtLogin: Bool) {
        NSApp.mainMenu = ApplicationMenu.make(delegate: self)
        rememberExternalApplication(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        let menu = NSMenu()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        statusItem.button?.toolTip = "Lenta " + version
        let versionItem = NSMenuItem(title: "Lenta " + version, action: nil, keyEquivalent: "")
        versionItem.isEnabled = false; menu.addItem(versionItem); menu.addItem(.separator())
        menu.addItem(withTitle: L10n.tr("Открыть Lenta"), action: #selector(toggle), keyEquivalent: "").target = self
        let searchItem = menu.addItem(withTitle: L10n.tr("Быстрый поиск"), action: #selector(toggleQuickSearch), keyEquivalent: "")
        searchItem.target = self
        let resume = menu.addItem(withTitle: L10n.tr("Продолжить сейчас"), action: #selector(pause), keyEquivalent: "")
        resume.target = self
        let options = NSMenu()
        for minutes in [5, 15, 60] {
            let item = options.addItem(withTitle: L10n.tr("Пауза на {0} мин", arguments: [String(minutes)]),
                                       action: #selector(schedulePause(_:)), keyEquivalent: "")
            item.tag = minutes
            item.target = self
        }
        options.addItem(withTitle: L10n.tr("Пауза до завтра"), action: #selector(pauseTomorrow), keyEquivalent: "").target = self
        let durations = NSMenuItem(title: L10n.tr("Приостановить запись"), action: nil, keyEquivalent: "")
        durations.submenu = options
        menu.addItem(durations)
        let preciseWheel = menu.addItem(withTitle: L10n.tr("Временно точная прокрутка"),
                                         action: #selector(togglePreciseWheel), keyEquivalent: "")
        preciseWheel.target = self
        wheelMenuObservation = model.mouse.$enabled.combineLatest(model.mouse.$temporarilyPrecise).sink { enabled, precise in
            preciseWheel.isHidden = !enabled
            preciseWheel.state = precise ? .on : .off
        }
        menu.addItem(.separator())
        for (title, selector, key) in [
            (L10n.tr("Настройки…"), #selector(settings), ","), (L10n.tr("Настройки Google Drive…"), #selector(googleDriveSettings), ""), (L10n.tr("Проверить обновления…"), #selector(checkUpdates), ""), (L10n.tr("Завершить Lenta"), #selector(quit), "q")] {
            if selector == #selector(checkUpdates), !updateChannelEnabled { continue }
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key); item.target = self; menu.addItem(item)
        }
        options.addItem(withTitle: L10n.tr("Пауза до ручного включения"), action: #selector(pauseManually), keyEquivalent: "").target = self
        recordingObservation = model.$paused.combineLatest(model.$pauseUntil, model.shortcuts.$custom).sink { [weak self] paused, until, shortcuts in
            guard let self else { return }
            resume.isHidden = !paused
            let key = shortcuts[ShortcutAction.quickSearch.rawValue] ?? ShortcutAction.quickSearch.initial
            searchItem.title = L10n.tr("Быстрый поиск") + "   " + key.title
            let status = until.map { L10n.tr("Пауза до ") + $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale)) }
                ?? L10n.tr("Запись приостановлена")
            versionItem.title = paused ? status : "Lenta " + version
            self.statusItem.button?.toolTip = paused ? status : versionItem.title
            self.statusItem.button?.imagePosition = .imageLeading
            self.statusItem.button?.title = paused ? " ⏸︎" : ""
        }
        statusItem.menu = menu
        panel = ClipboardPanel(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 240),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: launchedAtLogin)
        panel.isFloatingPanel = true; panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
        panel.contentView = NSHostingView(rootView: ClipboardView(model: model, panelState: panel.panelState,
            paste: { [weak self] in self?.paste($0, plain: $1) }, settings: { [weak self] in self?.settings() },
            connectMac: { [weak self] in self?.googleDriveSettings() },
            synchronize: { [weak self] in Task { await self?.model.synchronize() } },
            showUpdates: { [weak self] in self?.showSettings(.updates) }, sequencePaste: { [weak self] in self?.pasteNextInHistory() },
            searchFocusChanged: { [weak self] in self?.panel.searchFocused = $0 },
            pasteSeparated: { [weak self] ids, separator in
                guard let self else { return }
                let cards = self.model.markedClips
                guard cards.map(\.id) == ids, cards.count > 1 else { return }
                self.pasteRecords(cards, plain: true, separator: separator)
            }))
        model.panelSizeChanged = { [weak self] in
            guard let self, self.panel.isVisible, let screen = self.panel.screen else { return }
            var frame = self.panel.frame; frame.size.height = screen.visibleFrame.height * CGFloat(self.model.panelHeightFraction)
            self.panel.setFrame(frame, display: true)
        }
        if Self.smokeOutput == nil {
            for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                          NSWorkspace.sessionDidResignActiveNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(hidePrivateWindows(_:)),
                                                                 name: event, object: nil)
            }
            // Locking without sleep need not switch sessions. This supplementary
            // signal is best effort. Never trust its payload or use it to reveal UI.
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(hidePrivateWindows(_:)),
                name: Notification.Name("com.apple.screenIsLocked"), object: nil, suspensionBehavior: .deliverImmediately)
            cornerMonitor.show = { [weak self] in
                guard let self, !self.panel.isVisible, !self.previewController.hasHiddenEdits, self.settingsWindow?.isVisible != true,
                      NSApp.modalWindow == nil, !NSApp.windows.contains(where: { $0.isVisible && $0.isKeyWindow }),
                      !NSApp.currentSystemPresentationOptions.contains(.fullScreen) else { return }
                self.showPanel()
            }
            model.hotCornerChanged = { [weak self] in
                guard let self else { return }
                self.cornerMonitor.configure(self.model)
            }
            cornerMonitor.configure(model)
        }
        hotKey.action = { [weak self] in self?.toggle() }
        favoritesHotKey.action = { [weak self] in
            guard let self, !self.previewController.resumeEditedDraft() else { return }; self.model.openSection("Избранное")
            if self.panel.isVisible { self.model.resetResultSelection() } else { self.toggle() }
        }
        quickSearchHotKey.action = { [weak self] in self?.toggleQuickSearch() }
        pauseHotKey.action = { [weak self] in self?.model.toggleRecording() }
        sequenceHotKey.action = { [weak self] in self?.pasteNextInHistory() }
        model.previewRequested = { [weak self] clip, searchQuery in
            guard let self else { return }
            guard clip.content != nil, !self.previewController.resumeEditedDraft() else { return }
            let returnToSearch = self.quickSearch.isKeyWindow
            if returnToSearch { self.quickSearch.suspendForPreview(target: self.pasteTargetGeneration) }
            let returnToPanel = self.panel.isVisible
            let searchEditor = self.panel.searchFocused ? self.panel.firstResponder as? NSTextView : nil
            let range = searchEditor?.selectedRange()
            let query = self.model.query
            self.panel.orderOut(nil)
            let generation = self.pasteTargetGeneration
            self.previewController.show(clip, model: self.model, searchQuery: searchQuery, paste: { [weak self] item, plain in
                guard let self, self.pasteTargetGeneration == generation,
                      !returnToSearch || (self.quickSearch.awaitingPreview && self.quickTargetValid),
                      let current = self.model.replica.clips[clip.id], !current.deleted,
                      current.content?.value.fingerprint == clip.content?.value.fingerprint else {
                    throw LentaError.message(L10n.tr("Выберите доступные карточки."))
                }
                guard self.pasteRecords([item], plain: plain) else {
                    throw LentaError.message(self.model.error ?? L10n.tr("Не удалось записать содержимое в буфер обмена."))
                }
                if returnToSearch { self.quickSearch.dismiss() }
            }, onClose: { [weak self] in
                guard let self else { return }
                if returnToSearch {
                    self.quickSearch.resumeAfterPreview(target: self.pasteTargetGeneration, targetValid: self.quickTargetValid)
                } else if returnToPanel {
                    self.panel.makeKeyAndOrderFront(nil)
                    if let range { self.panel.restoreSearchSelection(range, query: query) }
                }
            })
        }
        model.shortcuts.validateGlobals = { [weak self] proposed in
            guard let self else { return }
            let keys: [(ShortcutAction, HotKey)] = [(.open, self.hotKey), (.favorites, self.favoritesHotKey), (.pause, self.pauseHotKey), (.queueNext, self.sequenceHotKey), (.quickSearch, self.quickSearchHotKey)]
            let old = Dictionary(uniqueKeysWithValues: keys.map { ($0.0, self.model.shortcuts.binding($0.0)) })
            keys.forEach { $0.1.unregister() }
            do { for (action, key) in keys { try key.register(proposed[action] ?? action.initial) } }
            catch {
                keys.forEach { $0.1.unregister() }
                for (action, key) in keys { try? key.register(old[action] ?? action.initial) }
                throw error
            }
        }
        do { try model.shortcuts.validateGlobals?(Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.filter(\.global).map { ($0, model.shortcuts.binding($0)) })) }
        catch { model.error = error.localizedDescription }
        #if LENTA_DICTATION
        if Self.smokeOutput == nil {
            DictationController.shared.makeHistoryWriter = { [weak self] source in
                self?.model.dictationWriter(for: source)
            }
        }
        #endif
        localKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible, self.panel.attachedSheet == nil, event.window === self.panel else { return event }
            if self.model.editingCollectionName { return event }
            if event.keyCode == 0 && event.modifierFlags.intersection([.command,.shift,.control,.option]) == .command,
               !(self.panel.firstResponder is NSTextView) { self.model.markAll(); return nil }
            let editor = self.panel.firstResponder as? NSTextView
            if editor?.hasMarkedText() == true { return event }
            // AppKit can install the field editor before SwiftUI reports focus.
            let searchEditor = (self.panel.searchFocused || editor?.isFieldEditor == true) ? editor : nil
            if let searchEditor, PanelSearchPreview.handle(event, editor: searchEditor, model: self.model) { return nil }
            let editingText = editor != nil
            if !editingText, event.modifierFlags.intersection([.command,.shift,.control,.option]) == .command {
                if event.keyCode == 9 { if !event.isARepeat { self.pasteSelected() }; return nil }
                if event.keyCode == 8 { if !event.isARepeat { _ = self.model.copyRecords(self.model.clipsForSelectedPaste, background: true) }; return nil }
            }
            if event.keyCode == 53 {
                if !event.isARepeat, !self.model.cancelPanelSelectionOrSearch() { self.panel.orderOut(nil) }
                return nil
            }
            let shortcuts = self.model.shortcuts
            if shortcuts.binding(.sidebar).matches(event) { self.model.sidebarCollapsed.toggle(); return nil }
            if shortcuts.binding(.search).matches(event) { self.model.focusSearchRequest += 1; return nil }
            for plain in [false, true] {
                if let index = shortcuts.slot(event, plain: plain) {
                    guard SearchEditor.isCurrent(searchEditor, query: self.model.query) else { return nil }
                    if let clip = self.model.clipForShortcut(at: index) { self.paste(clip, plain: plain) }; return nil
                }
            }
            if shortcuts.binding(.preview).matches(event), !(self.panel.firstResponder is NSTextView) {
                if let selected = self.model.focusedClip { self.model.previewRequested?(selected, self.model.highlightQuery(for: selected)) }; return nil
            }
            for action in [ShortcutAction.paste, .plainPaste] where shortcuts.binding(action).matches(event) {
                guard SearchEditor.allowsPaste(shortcuts.binding(action), editing: editingText) else { return event }
                guard SearchEditor.isCurrent(searchEditor, query: self.model.query) else { return nil }
                if !event.isARepeat { self.pasteSelected(plain: action == .plainPaste) }; return nil
            }
            return event
        }
        globalMouse = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.panel.orderOut(nil)
                if self.quickSearch.isVisible { self.quickSearch.dismiss() }
            }
        }
        model.updates.willShowUpdate = { [weak self] in self?.panel.orderOut(nil) }
        model.start()
        let launchedFromSpotlight = spotlightNavigation.start { [weak self] id in
            self?.previewSpotlightClip(id) ?? false
        }
        if (!launchedAtLogin && !launchedFromSpotlight) || Self.smokeOutput != nil { toggle() }
        if let output = Self.smokeOutput {
            verifyNormalLaunch(output: output)
        } else if LoginItemLaunch.isInstalledLaunch() {
            var loginItem = LoginItemSetting(service: SMAppService.mainApp, defaults: .standard)
            loginItem.applyDefaultIfNeeded()
        }
    }

    // Only the named fixture checks may contribute text to a launch report.
    // Avoid system descriptions and window titles, even for failed checks.
    private struct LaunchCheckFailure: Error {
        let message: String
        init(_ text: StaticString) { message = text.description }
        init(settingsCycle: Int) { message = "Settings cycle \(settingsCycle) opened an empty or duplicate window" }
    }

    private func verifyNormalLaunch(output: URL) {
        // Reach the same status menu, panel, hotkey registration and timers as a
        // normal Finder launch, then let the main run loop remain responsive.
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 1_500_000_000)
                guard let button = statusItem.button, !button.isHidden,
                      let content = panel.contentView,
                      model.fatalError == nil, !model.temporaryStorage else {
                    throw LaunchCheckFailure("Normal startup did not reach a usable application")
                }
                guard panel.isVisible else {
                    throw LaunchCheckFailure("The launch panel was hidden before verification")
                }
                content.layoutSubtreeIfNeeded()
                guard content.bounds.width > 0, content.bounds.height > 0,
                      let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
                    throw LaunchCheckFailure("The main panel could not be rendered")
                }
                content.cacheDisplay(in: content.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]), png.count > 2000 else {
                    throw LaunchCheckFailure("The rendered panel is empty")
                }
                try png.write(to: output.deletingPathExtension().appendingPathExtension("png"), options: .atomic)
                try await verifySettingsLifecycle(output: output)
                try await verifyEditingCommands()
                toggle()
                let report: [String: Any] = ["result": "LENTA_NORMAL_LAUNCH_OK", "pid": ProcessInfo.processInfo.processIdentifier,
                    "version": Diagnostic.version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""),
                    "panelVisible": panel.isVisible, "menuReady": true, "runLoopResponsive": true,
                    "settingsCycles": 9, "settingsWindowReused": true, "editingCommandsVerified": true,
                    "hotKeyRegistered": hotKey.isRegistered]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
                if !CommandLine.arguments.contains("--smoke-hold") { RunLoop.main.perform { NSApp.terminate(nil) } }
            } catch {
                let report = ["result": "LENTA_NORMAL_LAUNCH_FAILED", "error": (error as? LaunchCheckFailure)?.message ?? Diagnostic.errorCodes(error)]
                try? JSONSerialization.data(withJSONObject: report).write(to: output, options: .atomic)
                Darwin.exit(1)
            }
        }
    }

    private func verifySettingsLifecycle(output: URL) async throws {
        guard let mainMenu = NSApp.mainMenu, let appMenu = mainMenu.items.first?.submenu,
              let menuItem = appMenu.items.first(where: { $0.action == #selector(settings) }) else {
            throw LaunchCheckFailure("The application Settings command is missing")
        }
        var originalWindow: NSWindow?
        for cycle in 0..<9 {
            switch cycle % 3 {
            case 0: settings()
            case 1: appMenu.performActionForItem(at: appMenu.index(of: menuItem))
            default:
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                    characters: ",", charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43),
                      mainMenu.performKeyEquivalent(with: event) else {
                    throw LaunchCheckFailure("Command-comma did not open Settings")
                }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
            // NSApplication.windows also includes the status item's own window.
            // It remains visible for the lifetime of this menu-bar application.
            let visibleWindows = NSApp.windows.filter { $0.isVisible && ($0.canBecomeKey || $0.canBecomeMain) }
            guard let window = settingsWindow, window.isVisible,
                  window.contentView is NSHostingView<PreferencesView>,
                  visibleWindows.allSatisfy({ $0 === window }),
                  originalWindow == nil || originalWindow === window else {
                throw LaunchCheckFailure(settingsCycle: cycle)
            }
            originalWindow = window
            if cycle == 0, let view = window.contentView {
                view.layoutSubtreeIfNeeded()
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw LaunchCheckFailure("Settings could not be rendered")
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]), png.count > 2000 else {
                    throw LaunchCheckFailure("Settings rendered an empty window")
                }
                try png.write(to: output.deletingLastPathComponent().appendingPathComponent("settings-lifecycle.png"), options: .atomic)
            }
            window.performClose(nil)
            try await Task.sleep(nanoseconds: 100_000_000)
            guard !NSApp.windows.contains(where: { $0.isVisible && ($0.canBecomeKey || $0.canBecomeMain) }) else {
                throw LaunchCheckFailure("An orphan window remained after closing Settings")
            }
        }
    }

    private func verifyEditingCommands() async throws {
        // Exercise responder dispatch inside the real application event loop.
        // The command-line XCTest host does not reliably own a key window.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let editor = NSTextView(frame: window.contentView!.bounds)
        editor.allowsUndo = true
        editor.string = "Lenta settings"
        window.contentView = editor
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // WindowServer can finish activating a replacement process asynchronously.
        let focusDeadline = ProcessInfo.processInfo.systemUptime + 2
        while (!NSApp.isActive || NSApp.keyWindow !== window) && ProcessInfo.processInfo.systemUptime < focusDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard NSApp.isActive, window.makeFirstResponder(editor), NSApp.keyWindow === window,
              window.firstResponder === editor else {
            throw LaunchCheckFailure("The packaged editing fixture could not obtain keyboard focus")
        }
        func command(_ key: String, code: UInt16) async throws {
            guard NSApp.isActive, NSApp.keyWindow === window, window.firstResponder === editor else {
                throw LaunchCheckFailure("The packaged editing fixture lost keyboard focus")
            }
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code),
                  NSApp.mainMenu?.performKeyEquivalent(with: event) == true else {
                throw LaunchCheckFailure("The packaged editing shortcut was not dispatched")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try await command("a", code: 0)
        guard editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count) else {
            throw LaunchCheckFailure("Command-A did not select the focused editor's text")
        }
        editor.insertText("Replacement", replacementRange: editor.selectedRange())
        editor.breakUndoCoalescing()
        // Wait for AppKit to register this edit before dispatching the menu command.
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while editor.undoManager?.canUndo != true && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard editor.string == "Replacement", editor.undoManager?.canUndo == true else {
            throw LaunchCheckFailure("The packaged edit did not register for undo")
        }
        try await command("z", code: 6)
        guard editor.string == "Lenta settings" else {
            throw LaunchCheckFailure("Command-Z did not undo the focused editor's change")
        }
        try await command("w", code: 13)
        guard !window.isVisible else { throw LaunchCheckFailure("Command-W did not close the focused window") }
    }

    func application(_ application: NSApplication, willContinueUserActivityWithType type: String) -> Bool {
        !finishingTermination && spotlightNavigation.willContinue(type)
    }

    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        !finishingTermination && spotlightNavigation.receive(userActivity)
    }

    private func previewSpotlightClip(_ id: UUID) -> Bool {
        guard let clip = model.spotlightClip(id: id), let preview = model.previewRequested,
              NSApp.modalWindow == nil, panel.attachedSheet == nil, !model.editingCollectionName,
              !previewController.resumeEditedDraft() else { return false }
        if quickSearch.isVisible || quickSearch.awaitingPreview { quickSearch.dismiss() }
        panel.orderOut(nil)
        pasteNotice.dismiss()
        pasteTask?.cancel()
        rememberExternalApplication(NSWorkspace.shared.frontmostApplication)
        previousApp = lastExternalApp
        preview(clip, "")
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard panel != nil else { return false }
        if panel.isVisible { panel.makeKeyAndOrderFront(nil) } else { toggle() }
        return true
    }

    @objc func toggle() {
        if panel.isVisible { panel.orderOut(nil); return }
        showPanel()
    }

    private func showPanel() {
        guard !panel.isVisible, !previewController.resumeEditedDraft() else { return }
        if quickSearch.isVisible || quickSearch.awaitingPreview { quickSearch.dismiss() }
        pasteNotice.dismiss()
        pasteTask?.cancel()
        rememberExternalApplication(NSWorkspace.shared.frontmostApplication)
        previousApp = lastExternalApp
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else {
            model.error = L10n.tr("Не удалось определить экран. Откройте Lenta снова после подключения дисплея."); return
        }
        let area = screen.visibleFrame
        let width = min(area.width - 32, 1540)
        let height = area.height * CGFloat(model.panelHeightFraction)
        panel.setFrame(NSRect(x: area.midX - width / 2, y: area.minY + 16, width: width, height: height), display: true)
        model.resetResultSelection()
        panel.makeKeyAndOrderFront(nil)
        model.refreshClipboardOnOpen()
    }
    private var quickTargetValid: Bool {
        guard let app = previousApp else { return true }
        return !app.isTerminated && (previousWindow?.isFocused(in: app.processIdentifier) ?? true)
    }

    @objc private func toggleQuickSearch() {
        guard !previewController.resumeEditedDraft() else { return }
        if quickSearch.isVisible { quickSearch.dismiss(); return }
        guard NSApp.modalWindow == nil, panel.attachedSheet == nil, !model.editingCollectionName,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        pasteNotice.dismiss()
        pasteTask?.cancel()
        panel.orderOut(nil)
        rememberExternalApplication(NSWorkspace.shared.frontmostApplication)
        previousApp = lastExternalApp
        let generation = pasteTargetGeneration
        let deliver: (Clip, Bool) -> Void = { [weak self] clip, plain in
            guard let self, self.pasteTargetGeneration == generation, self.quickSearch.isKeyWindow else { return }
            self.quickSearch.dismiss()
            guard self.quickTargetValid else { return }
            self.paste(clip, plain: plain)
        }
        quickSearch.show(on: screen, model: model, paste: { deliver($0, false) }, plainPaste: { deliver($0, true) })
        model.refreshClipboardOnOpen()
    }

    @objc private func schedulePause(_ sender: NSMenuItem) { model.pauseFor(minutes: sender.tag) }
    @objc private func pauseTomorrow() { model.pauseRecording(until: RecordingPause.tomorrow()) }
    @objc private func pauseManually() { model.pauseRecording(until: nil) }
    @objc func pause() { model.toggleRecording() }
    @objc private func togglePreciseWheel() { model.mouse.temporarilyPrecise.toggle() }
    @objc private func hidePrivateWindows(_ notification: Notification) {
        cornerMonitor.resetVisit()
        Self.hideClipboardWindows(panel: panel, search: quickSearch, preview: previewController)
    }

    static func hideClipboardWindows(panel: ClipboardPanel, search: QuickSearchPanel, preview: QuickPreviewController) {
        panel.hideForPrivacy()
        preview.hideForPrivacy()
        // Keep a suspended search only while its target is needed to validate
        // a manual paste from the unfinished draft.
        if search.awaitingPreview && preview.hasHiddenEdits {
            preview.registerCloseHandler { [weak search] in search?.dismiss() }
        } else {
            search.dismiss()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        cornerMonitor.stop()
        #if LENTA_DICTATION
        if Self.smokeOutput == nil { DictationController.shared.shutdown() }
        #endif
        model.mouse.stopForTermination()
    }
    private var finishingTermination = false
    private var settlingUpdate = false
    private var terminationPrepared = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if LENTA_DICTATION
        if Self.smokeOutput == nil, DictationController.shared.busy {
            DictationController.shared.stopForPrivacy()
        }
        #endif
        if terminationPrepared { return .terminateNow }
        if settlingUpdate { return .terminateCancel }
        if finishingTermination { return .terminateLater }
        model.updates.revokeRelaunchForQuit()
        if model.updates.needsUpdateCleanupOnQuit || model.unresolvedPreviewSave != nil {
            // Sparkle enqueues cancellation on the main queue. A modal termination
            // loop can block that queue, so resume quitting once the reply has run.
            settlingUpdate = true
            Task { @MainActor in
                guard await model.updates.settleUpdateForQuit() else {
                    settlingUpdate = false
                    model.error = L10n.tr("Сначала завершите текущее обновление.")
                    return
                }
                guard await model.prepareForTermination(resolve: confirmFailedSave) else {
                    settlingUpdate = false
                    return
                }
                terminationPrepared = true
                settlingUpdate = false
                RunLoop.main.perform { sender.terminate(nil) }
            }
            return .terminateCancel
        }
        model.beginTermination()
        if !model.hasPendingWrites && !model.spotlightIndex.hasPendingWork { return .terminateNow }
        finishingTermination = true
        Task { @MainActor in
            let prepared = await model.prepareForTermination()
            finishingTermination = prepared
            sender.reply(toApplicationShouldTerminate: prepared)
        }
        return .terminateLater
    }
    private func confirmFailedSave(_ draft: PreviewTextDraft) -> AppModel.PreviewQuitChoice {
        // A privacy-hidden preview must stay hidden, including its text and title.
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr("Не удалось сохранить карточку.")
        if let error = draft.saveFailure, error != alert.messageText { alert.informativeText = error }
        alert.addButton(withTitle: L10n.tr("Сохранить весь текст как новую карточку"))
        alert.addButton(withTitle: L10n.tr("Отмена")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L10n.tr("Завершить Lenta")).hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .saveCopy
        case .alertThirdButtonReturn: return .discard
        default: return .cancel
        }
    }

    @objc func quit() { NSApp.terminate(nil) }

    @objc func checkUpdates() { showSettings(.updates); Task { await model.updates.check() } }

    @objc func settings() { showSettings(.general) }
    @objc func googleDriveSettings() { showSettings(.sync) }

    private func showSettings(_ page: PreferencesView.Page, showPasteOptions: Bool = false) {
        pasteNotice.dismiss()
        pasteTask?.cancel(); panel.orderOut(nil)
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 710),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = L10n.tr("Настройки Lenta"); window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 600, height: 540)
            window.center(); settingsWindow = window
        }
        let hosting = NSHostingView(rootView: PreferencesView(model: model, auth: model.auth, page: page, showPasteOptions: showPasteOptions))
        hosting.sizingOptions = []
        settingsWindow?.contentView = hosting
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func rememberExternalApplication(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.activationPolicy == .regular else { return }
        lastExternalApp = app
    }
    @objc private func applicationActivated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if quickSearch.awaitingPreview, app?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            quickSearch.dismiss()
        } else if quickSearch.isVisible, app?.processIdentifier != previousApp?.processIdentifier {
            quickSearch.dismiss()
        }
        rememberExternalApplication(app)
    }

    private func pasteNextInHistory() {
        guard !sequenceDeliveryInFlight, !previewController.resumeEditedDraft() else { return }
        let selectionID = model.sequenceSelectionID
        let changeCount = model.pasteboard.changeCount
        if quickSearch.isVisible { quickSearch.dismiss() }
        else if !panel.isVisible { previousApp = NSWorkspace.shared.frontmostApplication }
        let targetGeneration = pasteTargetGeneration
        sequenceDeliveryInFlight = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.model.captureAsync()
            self.sequenceDeliveryInFlight = false
            guard targetGeneration == self.pasteTargetGeneration, !self.previewController.resumeEditedDraft(),
                  self.model.sequenceRequestIsCurrent(selectionID: selectionID, changeCount: changeCount) else { return }
            guard let entry = self.model.prepareNextSequenceEntry(), let clip = self.model.replica.clips[entry.clipID] else {
                self.model.status = L10n.tr("Последовательность закончена. Можно начать с последних заново."); return
            }
            self.pasteRecords([clip], plain: false, sequenceEntryID: entry.id,
                              initialChangeCount: selectionID == nil ? nil : changeCount)
        }
    }
    private func pasteSelected(plain: Bool = false) { pasteRecords(model.clipsForSelectedPaste,plain:plain) }
    func paste(_ clip: Clip, plain: Bool) { pasteRecords([clip],plain:plain) }
    @discardableResult private func pasteRecords(_ clips: [Clip], plain: Bool, separator: String = "\n\n", sequenceEntryID: UUID? = nil,
                                                initialChangeCount: Int? = nil) -> Bool {
        pasteTask?.cancel()
        pasteNotice.dismiss()
        let board = model.pasteboard
        guard let expectedChangeCount = model.writeRecords(clips, plain: plain, background: true, separator: separator,
            expectedChangeCount: initialChangeCount ?? board.changeCount) else { return false }
        let fromSequence = sequenceEntryID != nil
        let target = previousApp.flatMap { app in
            app.isTerminated || app.activationPolicy != .regular ? nil : app
        }
        if fromSequence { sequenceDeliveryInFlight = true }
        panel.resignKey(); panel.orderOut(nil)
        let delivery = PasteEventPoster.delivery(to:target,permission:model.pastePermission,window:previousWindow,
                                                clipboardUnchanged:{ board.changeCount == expectedChangeCount })

        pasteTask = Task { @MainActor [weak self] in
            let result = await delivery.deliver(to: target?.processIdentifier)
            guard let self else { return }
            defer { if fromSequence { self.sequenceDeliveryInFlight = false } }
            guard result != .cancelled else { return }
            switch result {
            case .sent:
                self.model.recordPasted(clips.map(\.id))
                if let sequenceEntryID { self.model.finishSequenceEntry(sequenceEntryID) }
                self.model.status = L10n.tr("Вставлено в {0}", arguments: [String(describing: target?.localizedName ?? L10n.tr("приложение"))])
            case .permissionRequired, .eventFailed, .timedOut:
                if result == .permissionRequired {
                    await self.model.pastePermission.checkAgain(force: true)
                }
                guard !Task.isCancelled else { return }
                guard board.changeCount == expectedChangeCount else {
                    self.model.status = L10n.tr("Буфер изменился до вставки. Повторите команду.")
                    return
                }
                let message = ManualPasteNotice.message(for: result, destination: target?.localizedName ?? L10n.tr("приложение"))
                self.model.status = message
                self.pasteNotice.show(message: message, restart: self.model.pastePermission.restartNeeded) { [weak self] in
                    self?.showSettings(.general, showPasteOptions: true)
                }
            default:
                self.model.status = board.changeCount != expectedChangeCount
                    ? L10n.tr("Буфер изменился до вставки. Повторите команду.")
                    : L10n.tr("Скопировано · нажмите ⌘V в нужном приложении.")
            }
        }
        return true
    }
}

struct MaterialView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar; view.blendingMode = .behindWindow; view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct SearchBackground: ViewModifier {
    let style: ThemeAppearance

    @ViewBuilder func body(content: Content) -> some View {
        if style.usesMaterial {
            content.modifier(GoldenGateNavigation())
        } else {
            let shape = RoundedRectangle(cornerRadius: style.theme.controlRadius)
            content.background(style.surface, in: shape)
                .overlay(shape.strokeBorder(style.border, lineWidth: 1))
        }
    }
}

private struct GoldenGateNavigation: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        #else
        content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        #endif
    }
}

private struct IndexedCards: RandomAccessCollection {
    let cards: [Clip]
    var startIndex: Int { cards.startIndex }
    var endIndex: Int { cards.endIndex }
    subscript(index: Int) -> (index: Int, card: Clip) { (index, cards[index]) }
}

enum ShelfMotion: CaseIterable {
    case selection, insertion, sidebar

    func animation(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        switch self {
        case .selection: return .easeOut(duration: 0.18)
        case .insertion: return .easeOut(duration: 0.12)
        case .sidebar: return .easeInOut(duration: 0.16)
        }
    }
}

private struct PanelShortcutHelp: View {
    @ObservedObject var shortcuts: KeyboardShortcuts
    @State private var showingShortcuts = false

    var body: some View {
        let title = L10n.tr("Клавиши")
        Button { showingShortcuts.toggle() } label: {
            Image(systemName: "keyboard")
                .font(.system(size: 14))
                .foregroundStyle(showingShortcuts ? Color.accentColor : Color.primary)
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("lenta.toolbar.shortcuts")
        .accessibilityLabel(title)
        .help(title)
        .popover(isPresented: $showingShortcuts, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                shortcutRow(ShortcutAction.open.title, keys: shortcuts.binding(.open).title)
                shortcutRow(L10n.tr("Выбрать"), keys: "← →")
                ForEach([ShortcutAction.paste, .slots, .preview, .plainPaste, .plainSlots], id: \.self) { action in
                    let key = shortcuts.binding(action).title
                    let showSearchKey = action == .preview && PanelSearchPreview.available(shortcuts) && key != "⌘Y"
                    shortcutRow(action.title, keys: showSearchKey ? key + " · ⌘Y" : key)
                }
            }
            .padding(14)
            .frame(width: 282)
        }
    }

    private func shortcutRow(_ title: String, keys: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 0)
            Text(keys)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

struct ClipboardView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var style: ThemeAppearance { ThemeAppearance(theme: model.theme, scheme: scheme, contrast: contrast) }
    private var panelRadius: CGFloat { model.theme == .eleven ? 8 : 24 }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: AppModel
    var panelState: ClipboardPanelState? = nil
    let paste: (Clip, Bool) -> Void
    let settings: () -> Void
    let connectMac: () -> Void
    let synchronize: () -> Void
    var showUpdates: (() -> Void)? = nil
    var sequencePaste: (() -> Void)? = nil
    var searchFocusChanged: ((Bool) -> Void)? = nil
    var pasteSeparated: (([UUID], String) -> Void)? = nil
    @State private var showingTrash = false
    @State private var nearby: Clip?
    @State private var nearbyPreview: ClipboardPanelState.PreviewRequest?
    @State private var newCollectionName = ""
    @State private var creatingCollection = false
    @State private var collectionError = ""
    @FocusState private var collectionFocused: Bool
    @FocusState private var searchFocused: Bool
    func performDriveAction() {
        if model.simpleDeviceDisconnected || !model.canUseGoogleDrive { connectMac() }
        else { synchronize() }
    }

    var driveActionTitle: String {
        if model.simpleDeviceDisconnected { return SidebarSyncBadge.disconnected.help }
        if model.reconnectingGoogleDrive || model.auth.signingIn { return L10n.tr("Настройки Google Drive…") }
        if model.googleRecoveryRequired != nil { return L10n.tr("Восстановить доступ к Google Drive…") }
        if model.auth.connected { return L10n.tr("Синхронизировать") }
        return L10n.tr("Настройки Google Drive…")
    }
    var body: some View {
        VStack(spacing: 0) {
                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        BrandMark(size: 28)
                        Text("Lenta").font(model.theme.typeface(17, weight: .semibold))
                        sidebarToggle
                    }.frame(width: model.sidebarCollapsed ? 110 : CGFloat(model.sidebarWidth)-12, alignment: .leading)
                        .accessibilityIdentifier("lenta.brand")
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(searchGlyph)
                        TextField(model.activeRule == nil ? L10n.tr("Поиск везде") : L10n.tr("Поиск в коллекции"), text: $model.query)
                            .textFieldStyle(.plain).font(model.theme.typeface(14)).focused($searchFocused)
                            .accessibilityLabel(searchLabel)
                            .onChange(of: searchFocused, initial: true) { _, value in searchFocusChanged?(value) }
                        if !model.query.isEmpty {
                            Button { model.query = ""; searchFocused = true } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(searchGlyph)
                                    .frame(width: 24, height: 24).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel(L10n.tr("Сбросить поиск"))
                        } else if model.activeRule == nil && model.previousSearch != nil {
                            Button { model.restoreSearch(); searchFocused = true } label: {
                                Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(searchGlyph)
                            }.buttonStyle(.plain).help(L10n.tr("Перейти к поиску"))
                                .accessibilityLabel(L10n.tr("Перейти к поиску"))
                        }
                    }.padding(.horizontal, 12).frame(minWidth: 150, maxWidth: .infinity).frame(height: 38)
                        .modifier(SearchBackground(style: style))
                    HStack(spacing: 4) {
                        LibraryFilterButton(model: model)
                        let selectionID = model.sequenceSelectionID
                        let sequenceTitle = selectionID == nil ? L10n.tr("Вставлять историю с последних") : L10n.tr("Вставить следующее из очереди")
                        Menu {
                            Button(sequenceTitle + " · " + model.shortcuts.binding(.queueNext).title) {
                                if selectionID == model.sequenceSelectionID { sequencePaste?() }
                            }.disabled(selectionID != nil && model.sequenceRemaining == 0)
                            if let next = model.nextSequenceClip { Text(L10n.tr("Следующее: {0}", arguments:[String(next.displayTitle.prefix(80))])) }
                            if model.sequenceStarted {
                                Text(model.sequenceProgress)
                                Button(selectionID != nil && model.sequenceRemaining > 0
                                       ? L10n.tr("Отменить вставку по одной") : L10n.tr("Начать с последних заново")) {
                                    if selectionID == model.sequenceSelectionID { model.restartPasteSequence() }
                                }
                            }
                        } label: {
                            Label(model.sequenceStarted ? "\(model.sequenceRemaining)" : "", systemImage: "clock.arrow.circlepath")
                                .font(.system(size: 16))
                                .frame(minWidth: 30, minHeight: 30)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityIdentifier("lenta.toolbar.sequence")
                            .help(sequenceTitle + " · " + model.shortcuts.binding(.queueNext).title)
                            .accessibilityLabel(sequenceTitle)
                            .accessibilityValue(model.sequenceStarted ? model.sequenceProgress : "")
                        PanelShortcutHelp(shortcuts: model.shortcuts)
                    }
                    Rectangle().fill(style.border).frame(width: 1, height: 16).accessibilityHidden(true)
                    HStack(spacing: 4) {
                        if let until = model.pauseUntil, model.paused {
                            Text(until, format: .dateTime.hour().minute().locale(L10n.locale))
                                .font(.caption.monospacedDigit()).foregroundStyle(.orange).fixedSize()
                        }
                        Button { model.toggleRecording() } label: {
                            Image(systemName: model.paused ? "play.fill" : "pause.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.primary)
                                .frame(width: 30, height: 30).contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                            .help(model.pauseUntil.map { L10n.tr("Пауза до ") + $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.locale)) } ?? (model.paused ? L10n.tr("Начать запись") : L10n.tr("Приостановить запись")))
                            .accessibilityLabel(model.pauseUntil.map { L10n.tr("Пауза до ") + $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.locale)) } ?? (model.paused ? L10n.tr("Начать запись") : L10n.tr("Приостановить запись")))
                            .contextMenu {
                                if model.paused { Button(L10n.tr("Продолжить сейчас")) { model.toggleRecording() }; Divider() }
                                Button(L10n.tr("Пауза до ручного включения")) { model.pauseRecording(until: nil) }
                                Button(L10n.tr("Пауза до завтра")) { model.pauseRecording(until: RecordingPause.tomorrow()) }
                                ForEach([5, 15, 60], id: \.self) { minutes in
                                    Button(model.paused ? L10n.tr("Начать через {0} мин", arguments: [String(describing: minutes)]) : L10n.tr("Пауза на {0} мин", arguments: [String(describing: minutes)])) { model.pauseFor(minutes: minutes) }
                                }
                            }
                        Button(action: performDriveAction) {
                            let needsAttention = model.simpleDeviceDisconnected || model.googleRecoveryRequired != nil
                            Image(systemName: needsAttention ? "exclamationmark.circle.fill" : "arrow.triangle.2.circlepath")
                                .font(.system(size: 15))
                                .foregroundStyle(needsAttention ? Color.orange : Color.primary)
                                .frame(width: 30, height: 30).contentShape(Rectangle())
                        }.buttonStyle(.borderless).disabled(model.syncing)
                            .help(driveActionTitle)
                            .accessibilityLabel(driveActionTitle)
                    }
                }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
            HStack(spacing: 0) {
                if model.sidebarCollapsed {
                    compactNavigationSidebar
                } else {
                    navigationSidebar.overlay(alignment:.trailing) {
                        SidebarResizeHandle(model:model).frame(width:6).contentShape(Rectangle())
                            .help(L10n.tr("Потяните границу, чтобы изменить ширину меню. Двойной щелчок — исходная ширина."))
                    }
                }
                VStack(spacing: 0) {
                if let error = model.error {
                    ErrorBanner(message: error, pasteboard: model.pasteboard) { model.error = nil }
                        .padding(.horizontal, 20).padding(.bottom, 8)
                }
                if !model.marked.isEmpty { SelectionToolsView(model: model, pasteSeparated: pasteSeparated) }
                if let alternative = model.layoutAlternative {
                    Text(L10n.tr("Вариант раскладки „{0}“", arguments: [alternative]))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).privacySensitive()
                        .padding(.horizontal, 20).padding(.bottom, 4)
                }
                if let rule = model.activeRule {
                    HStack(spacing: 6) {
                        Text(rule.name).lineLimit(1).truncationMode(.tail)
                        Text("·")
                        Text(model.searching && model.clips.isEmpty ? "…" : String(model.clips.count))
                        Button { model.editingRule = rule } label: { Image(systemName: "slider.horizontal.3") }
                            .buttonStyle(.plain).help(L10n.tr("Изменить условия…"))
                            .accessibilityLabel(L10n.tr("Изменить условия…"))
                        Spacer()
                        if model.searchAllWords { wordSearchStatus }
                        if model.filter.active {
                            Button(L10n.tr("Сбросить фильтры")) { model.filter = ClipFilter() }.buttonStyle(.plain)
                        }
                    }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.bottom, 4)
                } else if model.hasPanelSearch {
                    HStack(spacing: 6) {
                        PanelSearchScope(model: model)
                        Text(model.searching && model.clips.isEmpty ? "…" : String(model.clips.count)).monospacedDigit()
                        Spacer()
                        if model.searchAllWords { wordSearchStatus }
                        if model.filter.active {
                            Button(L10n.tr("Сбросить фильтры")) { model.filter = ClipFilter() }.buttonStyle(.plain)
                        }
                    }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.bottom, 4)
                } else if model.filter.active && (!model.searching || !model.clips.isEmpty) {
                    HStack { Text(L10n.tr("По фильтрам: {0}", arguments: [String(describing: model.clips.count)])).font(.caption).foregroundStyle(.secondary); Button(L10n.tr("Сбросить")) { model.filter = ClipFilter() }.buttonStyle(.plain); Spacer() }.font(.caption).padding(.horizontal, 20).padding(.bottom, 4)
                }
                if model.searching && model.clips.isEmpty {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel(searchLabel)
                } else if model.clips.isEmpty {
                    emptyState(imageSearchNotice: model.incompleteImageSearchNotice)
                } else {
                    if let notice = model.incompleteImageSearchNotice {
                        Text(notice).font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20).padding(.bottom, 4)
                            .accessibilityIdentifier("lenta.search.ocr-incomplete")
                    }
                    GeometryReader { geometry in
                    // Keep a separate lane for both legacy and overlay scrollers.
                    let cardHeight = max(1, geometry.size.height - 39)
                    let singleFocus = model.marked.isEmpty ? model.focusedClip?.id : nil
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 12) {
                                ForEach(IndexedCards(cards: model.clips), id: \.card.id) { index, clip in
                                    cardView(clip, index: index, width: 218, height: cardHeight,
                                             highlighted: model.marked.contains(clip.id) || singleFocus == clip.id)
                                }
                            }.padding(.horizontal, 20).padding(.top, 5).padding(.bottom, 18)
                                .background(ThinScrollbars(horizontalWheel: true, identifier: "lenta.history.shelf", mouse: model.mouse))
                        }.onChange(of: model.selected) { _, value in
                            guard let value, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                            withAnimation(ShelfMotion.selection.animation(reduceMotion: reduceMotion)) {
                                proxy.scrollTo(value, anchor: .center)
                            }
                        }
                    }
                    }
                }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .top) { ZStack { PanelResizeHandle(model: model); Capsule().fill(Color.secondary.opacity(0.25)).frame(width: 30, height: 3).allowsHitTesting(false) }.frame(height: 9).help(L10n.tr("Потяните, чтобы изменить высоту ленты")) }
        .animation(ShelfMotion.sidebar.animation(reduceMotion: reduceMotion), value: model.sidebarCollapsed)
        .background {
            if style.usesMaterial {
                MaterialView()
                if model.theme == .goldenGate { style.canvas.opacity(0.55) }
            } else {
                style.canvas
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: panelRadius).strokeBorder(style.usesMaterial ? Color.white.opacity(0.25) : style.border, lineWidth: 0.7))
        .tint(model.theme == .system ? nil : style.accent)
        .environment(\.locale, L10n.locale)
        .sheet(item: $nearby, onDismiss: {
            // The preview hides the panel. Wait for its sheet to detach first.
            defer { nearbyPreview = nil }
            guard let request = nearbyPreview, request.canPresent(in: panelState),
                  let card = model.replica.clips[request.id], !card.deleted else { return }
            model.previewRequested?(card, "")
        }) { clip in
            NearbyCardsView(model: model, clip: clip) { id in
                guard panelState?.isVisible != false else { return }
                nearbyPreview = .init(id: id, generation: panelState?.privacyGeneration)
            }
        }
        .sheet(item: $model.editingRule) { rule in SmartCollectionEditor(model: model, draft: rule) }
        .sheet(isPresented: $showingTrash) { StorageManagementView(model: model, showTrash: true) }
        .onAppear { searchFocused = true }
        .onChange(of: model.clips.prefix(9).map(\.id), initial: true) { _, ids in
            model.displayedShortcutIDs = ids
        }
        .onReceive(model.shortcuts.objectWillChange) { model.objectWillChange.send() }
        .onChange(of: model.focusSearchRequest) { _, _ in searchFocused = true }
        .onReceive(model.auth.objectWillChange) { _ in model.objectWillChange.send() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if note.object is ClipboardPanel { searchFocused = true }
        }
        .onKeyPress(.rightArrow) { if model.editingCollectionName { return .ignored }; move(1); return .handled }
        .onKeyPress(.leftArrow) { if model.editingCollectionName { return .ignored }; move(-1); return .handled }
    }
    private var sidebarToggle: some View {
        Button { model.sidebarCollapsed.toggle() } label: { Image(systemName: "sidebar.left").frame(width: 22, height: 22) }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help((model.sidebarCollapsed ? L10n.tr("Развернуть левое меню") : L10n.tr("Свернуть левое меню")) + " · " + model.shortcuts.binding(.sidebar).title)
            .accessibilityLabel(model.sidebarCollapsed ? L10n.tr("Развернуть левое меню") : L10n.tr("Свернуть левое меню"))
    }
    private var compactNavigationSidebar: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(spacing: 4) {
                    sidebar("История", icon: "clock", color: .blue, count: nil, systemSection: true, iconsOnly: true)
                    sidebar("Избранное", icon: "star.fill", color: .orange, count: nil, systemSection: true, iconsOnly: true)
                    FrequentDestination(model: model, compact: true)
                    ForEach(model.otherDevices) { device in
                        SidebarDestination(model: model, title: device.name, icon: "laptopcomputer", color: .blue,
                            count: nil, sectionID: AppModel.deviceSection(device.id), acceptsDrop: false, iconsOnly: true)
                    }
                    InboxDestination(model: model, compact: true)
                    if !model.collections.isEmpty || !model.smartCollections.isEmpty { Divider().padding(.vertical, 6) }
                    SmartDestinations(model: model, compact: true)
                    ForEach(model.collections, id: \.self) { title in
                        sidebar(title, icon: "folder.fill", color: model.collectionColor(title), count: nil, iconsOnly: true)
                    }
                    Button { beginCollectionCreation() } label: {
                        Image(systemName: "folder.badge.plus").frame(maxWidth: .infinity).frame(height: 30)
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                        .help(L10n.tr("Создать коллекцию")).accessibilityLabel(L10n.tr("Создать коллекцию"))
                        .popover(isPresented: $creatingCollection, arrowEdge: .trailing) { collectionEditor }
                }.padding(.vertical, 4).padding(.horizontal, 8)
                    .background(ThinScrollbars(identifier: "lenta.sidebar.navigation", mouse: model.mouse))
            }.frame(maxHeight: .infinity).clipped()
            Divider().padding(.horizontal, 10)
            Button(action: settings) {
                Image(systemName: "gearshape").frame(maxWidth: .infinity).frame(height: 32)
            }.buttonStyle(.plain).foregroundStyle(.secondary)
                .help(L10n.tr("Настройки")).accessibilityLabel(L10n.tr("Настройки"))
                .accessibilityIdentifier("lenta.sidebar.settings")
                .padding(.horizontal, 8).padding(.vertical, 4)
        }.frame(width: 56)
            .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.06)).frame(width: 1).allowsHitTesting(false) }
    }
    private var navigationSidebar: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 180
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 4) {
                        sidebar("История", icon: "clock", color: .blue, count: model.historySidebarCount, systemSection: true)
                        sidebar("Избранное", icon: "star.fill", color: .orange, count: model.favoriteCount, systemSection: true)
                        FrequentDestination(model: model)
                        ForEach(model.otherDevices) { device in
                            SidebarDestination(model: model, title: device.name, icon: "laptopcomputer", color: .blue,
                                count: model.historyCount(on: device.id), sectionID: AppModel.deviceSection(device.id), acceptsDrop: false)
                                .contextMenu {
                                    Button(L10n.tr("Скрыть устройство из меню")) { do { try model.setDeviceHidden(device.id,hidden:true) } catch { model.error = error.localizedDescription } }
                                }
                        }
                        InboxDestination(model: model)
                        HStack {
                            Text(L10n.tr("КОЛЛЕКЦИИ")).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Button { beginCollectionCreation() } label: {
                                Image(systemName: "plus").font(.system(size: 12, weight: .medium)).frame(width: 24, height: 24).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .help(L10n.tr("Создать коллекцию")).accessibilityLabel(L10n.tr("Создать коллекцию"))
                            .popover(isPresented: $creatingCollection, arrowEdge: .top) { collectionEditor }
                        }.padding(.leading, 12).padding(.trailing, 6).padding(.top, 8).padding(.bottom, 2)
                            .contextMenu {
                                Button(L10n.tr("Создать коллекцию…")) { beginCollectionCreation() }
                                Divider()
                                Button(L10n.tr("По названию")) { model.orderCollectionsByName = true }
                                Button(L10n.tr("Вернуть мою сортировку")) { model.orderCollectionsByName = false }
                            }
                        SmartDestinations(model: model)
                        ForEach(model.collections, id: \.self) { title in sidebar(title, icon: "folder.fill", color: model.collectionColor(title), count: model.records(in: title).count) }
                    }.padding(.horizontal, 8).padding(.vertical, 4)
                        .background(ThinScrollbars(identifier: "lenta.sidebar.navigation", mouse: model.mouse))
                }.frame(maxHeight: .infinity).clipped()
                Divider().padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 6)
                SidebarStatusView(model: model, updates: model.updates, compact: compact,
                    settings: settings, connect: connectMac, showUpdates: showUpdates ?? settings)
                    .padding(.horizontal, 8)
            }.frame(width: CGFloat(model.sidebarWidth), height: geometry.size.height)
        }.frame(width: CGFloat(model.sidebarWidth))
    }
    private func cardView(_ clip: Clip, index: Int, width: CGFloat, height: CGFloat?, highlighted: Bool) -> some View {
        let preview = {
            searchFocused = false
            model.previewRequested?(clip, model.highlightQuery(for: clip))
        }
        let markTitle = model.marked.contains(clip.id) ? L10n.tr("Снять выделение") : L10n.tr("Выделить карточку")
        let toggleMark = {
            model.toggleCardMark(clip.id)
            searchFocused = false
        }
        return CardReorderTarget(enabled: model.canReorderCards, target: clip.id, receive: { model.moveCards($0, onto: clip.id) }, receivePositioned: { model.moveCards($0, adjacentTo: clip.id, after: $1) }, cardWidth: width, cardHeight: height, preview: preview, externalDrag: {
            model.focusCard(clip.id); searchFocused = false
            do { return try ClipboardTransfer.dragItems(model.clipsForDrag(clip)) }
            catch { model.error = error.localizedDescription; return nil }
        }, groupedDrag: { model.marked.contains(clip.id) && model.marked.count > 1 }, click: {
            model.selectCard(clip.id,modifiers:NSEvent.modifierFlags); searchFocused = false
        }, favorite: { model.requestToggleFavorite(clip.id) }) { actions in
        ClipCard(theme: model.theme, panelState: panelState, clip: clip, index: index, selected: highlighted, collectionColor: model.collectionColor(model.collectionName(clip.collection?.value ?? "")), collectionLabel: model.collectionName(clip.collection?.value ?? ""),
                                        pinned: model.isPinned(clip.id), actions: actions, slotHint: model.shortcuts.binding(.slots).title.replacingOccurrences(of: "1–9", with: String(index + 1)), cardWidth: width, originLabel: model.isGlobalSearch || model.section == AppModel.inbox || model.section == AppModel.frequent || (clip.content?.stamp.device != model.deviceID && (model.selectedRule != nil || model.section == "История")) ? clip.content?.value.deviceName : nil,
                                        nextInQueue: model.nextMarkedCardID == clip.id, searchQuery: model.highlightQuery(for: clip), recognized: model.textIndex.enabled ? model.textIndex.entries[clip.id] : nil)
                                        .equatable()
                                        .clipped()
                                        .help(L10n.tr("Control + перетаскивание вверх скрывает Lenta и открывает поле под ней"))
                                        .onDrag { model.focusCard(clip.id); searchFocused = false; return ClipReference(id: clip.id).itemProvider(content: clip.content?.value) }
                                        .onTapGesture(count: 2) { paste(clip, false) }
                                        .onTapGesture { model.selectCard(clip.id, modifiers: NSEvent.modifierFlags); searchFocused = false }
                                        .accessibilityAction(.default) { model.selectCard(clip.id); searchFocused = false }
                                        .accessibilityAction(named: Text(markTitle), toggleMark)
                                        .accessibilityAction(named: Text(L10n.tr("Вставить"))) { paste(clip, false) }
                                        .accessibilityAction(named: Text(L10n.tr("Быстрый просмотр")), preview)
                                        .contextMenu {
                                            Button(markTitle, action: toggleMark)
                                            Button(L10n.tr("Быстрый просмотр"), action: preview)
                                            Button(L10n.tr("Что копировал рядом")) { nearby = clip }
                                            Divider()
                                            Button(L10n.tr("Вставить")) { paste(clip, false) }
                                            if clip.content?.value.supportsPlainText == true { Button(L10n.tr("Вставить обычным текстом")) { paste(clip, true) } }
                                            if clip.content?.value.supportsPlainText == true {
                                                Menu(L10n.tr("Текст")) { CardTextTools(model: model, clip: clip, paste: paste) }
                                            }
                                            Divider()
                                            Button(L10n.tr("Переименовать…")) {
                                                prompt(L10n.tr("Название карточки"), initial: clip.title?.value ?? "") { value in
                                                    do { try model.renameCard(clip.id, to: value) }
                                                    catch { model.error = error.localizedDescription }
                                                }
                                            }
                                            Button(model.isPinned(clip.id) ? L10n.tr("Открепить") : L10n.tr("Закрепить")) {
                                                do { try model.setPinned(clip.id, !model.isPinned(clip.id)) }
                                                catch { model.error = error.localizedDescription }
                                            }
                                            Button(clip.isFavorite ? L10n.tr("Убрать из избранного") : L10n.tr("В избранное")) { model.requestToggleFavorite(clip.id) }
                                            Button(L10n.tr("В коллекцию…")) {
                                                prompt(L10n.tr("Коллекция"), initial: model.collectionName(clip.collection?.value ?? "")) {
                                                    applyCollectionPrompt($0, clip: clip.id)
                                                }
                                            }
                                            if model.canUseGoogleDrive && !model.otherDevices.isEmpty {
                                                Menu(L10n.tr("Отправить на Mac")) {
                                                    ForEach(model.otherDevices) { device in
                                                        Button(device.name) {
                                                            do { try model.sendCard(clip.id, to: device.id) }
                                                            catch { model.error = error.localizedDescription }
                                                        }
                                                    }
                                                }
                                            }
                                            Divider()
                                            if model.section == AppModel.inbox && !model.isGlobalSearch {
                                                let deliveries = model.inboxDeliveryIDs(for: clip.id)
                                                Button(L10n.tr("Убрать из входящих на этом Mac")) {
                                                    do { try model.dismissInboxDeliveries(deliveries) }
                                                    catch { model.error = error.localizedDescription }
                                                }.disabled(deliveries.isEmpty)
                                            }
                                            CardExclusionAction(model: model, id: clip.id)
                                            Button(L10n.tr("Удалить со всех устройств"), role: .destructive) {
                                                let alert = NSAlert(); alert.messageText = L10n.tr("Удалить запись со всех устройств?")
                                                alert.informativeText = model.deleteExplanation
                                                alert.addButton(withTitle: L10n.tr("Отмена")); alert.addButton(withTitle: L10n.tr("Удалить"))
                                                if alert.runModal() == .alertSecondButtonReturn { model.requestChange(.delete, clip: clip.id) }
                                            }
                                        }.id(clip.id)
        }.frame(maxHeight: .infinity).id(clip.id)
    }
    private var collectionEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Новая коллекция")).font(.headline)
            TextField(L10n.tr("Название"), text: $newCollectionName).textFieldStyle(.roundedBorder)
                .focused($collectionFocused).onSubmit { addCollection() }
            if !collectionError.isEmpty { Text(collectionError).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(L10n.tr("Отмена")) { creatingCollection = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr("Создать")) { addCollection() }.buttonStyle(.borderedProminent)
                    .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Divider()
            Button {
                let name = newCollectionName
                creatingCollection = false
                DispatchQueue.main.async { model.beginSmartCollection(name: name) }
            } label: {
                Label(L10n.tr("Умная коллекция…"), systemImage: "folder.badge.gearshape")
            }.buttonStyle(.link)
        }.padding(16).frame(width: 260)
            .onAppear { model.editingCollectionName = true; collectionFocused = true }
            .onDisappear { model.editingCollectionName = false; newCollectionName = ""; collectionError = "" }
    }
    private var searchGlyph: Color {
        let color = scheme == .dark ? Color.white : Color.black
        return color.opacity(contrast == .increased ? 1 : 0.68)
    }
    private var searchLabel: String {
        if let rule = model.activeRule { return L10n.tr("Поиск в коллекции") + " · " + rule.name }
        if model.sectionSearch != nil, let choice = model.sectionSearchChoice { return L10n.tr("Поиск") + " · " + choice.name }
        return L10n.tr("Поиск по всем устройствам и коллекциям")
    }
    private var searchingEmptyFavorites: Bool {
        model.hasPanelSearch && model.section == "Избранное" && model.favoriteCount == 0 &&
            model.activeRule == nil && !model.filter.active && model.sectionSearch != nil
    }
    private var emptyTitle: String {
        if searchingEmptyFavorites { return L10n.tr("Избранное пока пусто") }
        if model.activeRule != nil || model.hasPanelSearch || model.filter.active { return L10n.tr("Ничего не найдено") }
        if model.section == "История" { return L10n.tr("Всё нужное — под рукой") }
        if model.section == "Избранное" { return L10n.tr("Избранное пока пусто") }
        if model.section == AppModel.frequent { return L10n.tr("Частое") }
        if model.section.hasPrefix("device:") { return L10n.tr("История этого Mac пока пуста") }
        return L10n.tr("Коллекция пока пуста")
    }
    private var emptyDescription: String {
        if searchingEmptyFavorites { return L10n.tr("Нажмите звезду на карточке или перетащите её на «Избранное».") }
        if model.filter.active { return L10n.tr("Измените тип, приложение или период копирования.") }
        if model.hasPanelSearch || (model.activeRule != nil && !model.query.isEmpty) { return L10n.tr("Попробуйте другое слово или источник.") }
        if model.activeRule != nil { return L10n.tr("Новые совпадения со всех устройств появятся здесь автоматически.") }
        if model.section == "История" { return model.paused ? L10n.tr("Нажмите «Начать запись» — аккаунт и интернет не нужны.") : L10n.tr("Копируйте текст, ссылки, изображения или PDF — они появятся здесь.") }
        if model.section == "Избранное" { return L10n.tr("Нажмите звезду на карточке или перетащите её на «Избранное».") }
        if model.section == AppModel.frequent { return L10n.tr("Здесь появятся карточки, которые вы вставляли хотя бы дважды.") }
        if model.section.hasPrefix("device:") { return L10n.tr("Проверьте запись на том Mac и дождитесь обмена через Google Drive.") }
        return L10n.tr("Добавляйте карточки из истории перетаскиванием или через меню карточки.")
    }
    private func emptyState(imageSearchNotice: String?) -> some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 150
            VStack(spacing: compact ? 8 : 12) {
                if !compact {
                    Image(systemName: model.activeRule != nil || model.hasPanelSearch || model.filter.active ? "magnifyingglass" : model.section == "Избранное" ? "star" : model.section == "История" || model.section.hasPrefix("device:") ? "rectangle.stack" : "folder")
                        .font(.system(size: 32)).foregroundStyle(.tertiary)
                }
                if let imageSearchNotice {
                    Text(imageSearchNotice).font(.system(size: compact ? 15 : 18, weight: .medium))
                        .multilineTextAlignment(.center).lineLimit(2)
                        .accessibilityIdentifier("lenta.search.ocr-incomplete")
                } else {
                    Text(emptyTitle).font(.system(size: compact ? 15 : 18, weight: .medium)).lineLimit(1)
                }
                if imageSearchNotice == nil && geometry.size.height >= 100 {
                    Text(emptyDescription).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2)
                }
                emptyActions
            }.padding(.horizontal, 24).frame(width: geometry.size.width, height: geometry.size.height)
        }
    }
    private var wordSearchStatus: some View {
        HStack(spacing: 5) {
            Text(L10n.tr("Все слова"))
            Button { model.setSearchAllWords(false) } label: { Text(L10n.tr("Искать фразу")).underline() }
                .buttonStyle(.plain).foregroundStyle(Color.primary)
        }.lineLimit(1)
    }
    private var emptyActions: some View {
        HStack {
            if model.activeRule != nil || model.hasPanelSearch || model.filter.active {
                if model.canSearchAllWords {
                    Button(L10n.tr("Искать по всем словам")) { model.setSearchAllWords(true) }
                }
                if model.filter.active { Button(L10n.tr("Сбросить фильтры")) { model.filter = ClipFilter() } }
                if model.sectionSearch != nil && model.hasPanelSearch {
                    Button(L10n.tr("Искать везде")) { model.searchCurrentSection(false) }
                } else if !model.query.isEmpty {
                    Button(L10n.tr("Сбросить поиск")) { model.query = "" }
                } else if !model.filter.active, let rule = model.activeRule {
                    Button(L10n.tr("Изменить условия…")) { model.editingRule = rule }
                }
            } else if model.section == "История" {
                if model.paused { Button(L10n.tr("Начать запись")) { model.toggleRecording() }.buttonStyle(.borderedProminent) }
                if model.simpleDeviceDisconnected || !model.auth.connected || model.googleRecoveryRequired != nil { Button(driveActionTitle, action: connectMac) }
            } else if model.section.hasPrefix("device:"), model.section != AppModel.frequent {
                Button(driveActionTitle, action: performDriveAction).disabled(model.syncing)
            } else { Button(L10n.tr("Открыть историю")) { model.section = "История"; model.selected = model.clips.first?.id } }
        }
    }
    private func addCollection() {
        do { try model.createCollection(newCollectionName); newCollectionName = ""; creatingCollection = false }
        catch { collectionError = error.localizedDescription }
    }
    private func move(_ delta: Int) {
        // SwiftUI can deliver key repeats during a view update. Resolve focus
        // in order on the next main-queue turn, including consecutive repeats.
        DispatchQueue.main.async { [weak model, section = model.section] in
            guard let model, model.section == section, !model.editingCollectionName else { return }
            let clips = model.clips
            guard !clips.isEmpty else { return }
            let focus = model.focusedClip?.id
            let current = clips.firstIndex(where: { $0.id == focus }) ?? 0
            model.selectCard(clips[min(clips.count - 1, max(0, current + delta))].id)
        }
    }
    private func beginCollectionCreation() { NSApp.activate(ignoringOtherApps: true); collectionError = ""; creatingCollection = true }
    private func sidebar(_ title: String, icon: String, color: Color, count: Int?, systemSection: Bool = false, iconsOnly: Bool = false) -> some View {
        SidebarDestination(model: model, title: title, icon: icon, color: color, count: count, displayTitle: systemSection ? L10n.tr(title) : nil, iconsOnly: iconsOnly)
            .contextMenu {
                Button(L10n.tr("По новизне")) { model.sortCardsByDate(in: title) }
                Button(L10n.tr("Вернуть мою сортировку")) { model.restoreManualOrder(in: title) }.disabled(!model.hasManualOrder(in: title))
                Divider()
                if model.collections.contains(title) {
                    Button(L10n.tr("Создать коллекцию…")) { beginCollectionCreation() }
                    Button(L10n.tr("Переименовать коллекцию…")) {
                        prompt(L10n.tr("Новое название коллекции"), initial: title) { name in
                            do { try model.renameCollection(title, to: name) } catch { model.error = error.localizedDescription }
                        }
                    }
                    Button(L10n.tr("Удалить коллекцию…"), role: .destructive) { confirmSectionAction(title, delete: true) }
                }
                if title == "История" {
                    Button(L10n.tr("Корзина")) { showingTrash = true }
                }
                Button(L10n.tr("Очистить всё…"), role: .destructive) { confirmSectionAction(title, delete: false) }
            }
    }
    private func confirmSectionAction(_ section: String, delete: Bool) {
        let alert = NSAlert()
        alert.messageText = delete ? L10n.tr("Удалить коллекцию «{0}»?", arguments: [String(describing: section)]) : L10n.tr("Очистить «{0}»?", arguments: [String(describing: section)])
        alert.informativeText = section == "История" ? model.deleteExplanation
            : section == "Избранное" ? L10n.tr("Снять звёзды со всех карточек на всех устройствах? Сами карточки останутся в истории.")
            : L10n.tr("Карточки будут убраны из коллекции на всех устройствах и останутся в истории.") + (delete ? L10n.tr(" Коллекция будет удалена.") : "")
        alert.addButton(withTitle: L10n.tr("Отмена")); alert.addButton(withTitle: delete ? L10n.tr("Удалить коллекцию") : L10n.tr("Очистить"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        model.requestClearSection(section, delete: delete)
    }
    func applyCollectionPrompt(_ name: String, clip: UUID) {
        model.requestChange(.collection(name.trimmingCharacters(in: .whitespacesAndNewlines)), clip: clip)
    }
    private func prompt(_ title: String, initial: String, apply: (String) -> Void) {
        let alert = NSAlert(); alert.messageText = title
        let field = NSTextField(string: initial); field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field; alert.window.initialFirstResponder = field; alert.addButton(withTitle: L10n.tr("Сохранить")); alert.addButton(withTitle: L10n.tr("Отмена"))
        if alert.runModal() == .alertFirstButtonReturn { apply(field.stringValue) }
    }
}

struct ClipCard: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.actions === rhs.actions && lhs.panelState === rhs.panelState && lhs.selected == rhs.selected &&
        lhs.index == rhs.index && lhs.theme == rhs.theme && lhs.cardWidth == rhs.cardWidth &&
        lhs.pinned == rhs.pinned && lhs.nextInQueue == rhs.nextInQueue &&
        lhs.collectionColor == rhs.collectionColor && lhs.collectionLabel == rhs.collectionLabel &&
        lhs.originLabel == rhs.originLabel && lhs.slotHint == rhs.slotHint &&
        lhs.searchQuery == rhs.searchQuery &&
        lhs.recognized?.fingerprint == rhs.recognized?.fingerprint &&
        lhs.recognized?.formatVersion == rhs.recognized?.formatVersion &&
        lhs.recognized?.text == rhs.recognized?.text &&
        lhs.clip.id == rhs.clip.id && lhs.clip.favorite == rhs.clip.favorite &&
        lhs.clip.title == rhs.clip.title && lhs.clip.collection == rhs.clip.collection &&
        lhs.clip.touched == rhs.clip.touched && lhs.clip.content == rhs.clip.content
    }

    // The native drag target hosts every card in its own SwiftUI tree.
    var theme: LentaTheme = .system
    var panelState: ClipboardPanelState? = nil
    @Environment(\.colorScheme) private var scheme
    private var style: ThemeAppearance { ThemeAppearance(theme: theme, scheme: scheme, contrast: contrast) }
    @Environment(\.colorSchemeContrast) private var contrast
    let clip: Clip
    let index: Int
    let selected: Bool
    var collectionColor: Color = .purple
    var collectionLabel: String? = nil
    var pinned = false
    let actions: CardButtonActions
    var slotHint: String? = nil
    var cardWidth: CGFloat = 218
    var originLabel: String? = nil
    var nextInQueue = false
    var searchQuery = ""
    var recognized: LocalTextIndex.Entry? = nil
    @State private var hovered = false
    @State private var previewImage: NSImage?
    private var kind: ClipKind { clip.content?.value.kind ?? .text }
    @StateObject private var textCache = CardPreviewCache()
    private var color: Color { switch kind { case .link: return .blue; case .code: return .purple; case .image: return .pink; default: return .orange } }
    private var icon: String { switch kind { case .link: return "link"; case .code: return "chevron.left.forwardslash.chevron.right"; case .image: return "photo"; default: return "text.alignleft" } }
    var body: some View {
        let snippet = textCache.preview(clip)
        VStack(alignment: .leading, spacing: cardWidth < 160 ? 8 : 12) {
            HStack(spacing: cardWidth < 160 ? 5 : 7) {
                SourceAppIcon(content: clip.content?.value, fallback: icon, tint: color)
                let source = clip.content?.value.source ?? L10n.tr("Приложение")
                Text(SearchExcerpt.sourceLabel(source, query: searchQuery, contrast: contrast))
                    .foregroundStyle(.secondary).lineLimit(1).help(source)
                Spacer()
                if pinned { Image(systemName: "pin.fill").foregroundStyle(style.accent).accessibilityLabel(L10n.tr("Закреплено")) }
                if let name = collectionLabel ?? clip.collection?.value, !name.isEmpty {
                    Circle().fill(collectionColor).frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                        .help(L10n.tr("Коллекция: {0}", arguments: [String(describing: name)])).accessibilityLabel(L10n.tr("Коллекция: {0}", arguments: [String(describing: name)]))
                }
                if hovered || cardWidth >= 180 {
                    Button(action: { actions.preview() }) { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.plain).help(L10n.tr("Быстрый просмотр"))
                        .accessibilityLabel(L10n.tr("Быстрый просмотр"))
                }
                Button(action: { actions.favorite() }) {
                    Image(systemName: clip.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(clip.isFavorite ? Color.orange : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(clip.isFavorite ? L10n.tr("Убрать из избранного") : L10n.tr("В избранное"))
                .accessibilityLabel(clip.isFavorite ? L10n.tr("Убрать из избранного") : L10n.tr("В избранное"))
            }.font(.system(size: 11))
            if searchQuery.isEmpty, let title = clip.title?.value, !title.isEmpty {
                Text(title).font(theme.typeface(cardWidth < 160 ? 13 : 15, weight: .semibold))
                    .lineLimit(cardWidth < 160 ? 1 : 2)
                    .truncationMode(.middle)
                    .help(title)
                    .layoutPriority(1)
            }
            if !searchQuery.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SearchExcerpt(clip: clip, query: searchQuery, recognized: recognized)
                        .font(theme.typeface(14)).lineSpacing(3).lineLimit(5).layoutPriority(1)
                    if let image = previewImage {
                        Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if snippet.composite {
                VStack(alignment: .leading, spacing: 6) {
                    if let image = previewImage { Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 76).clipShape(RoundedRectangle(cornerRadius: 6)) }
                    if !snippet.body.isEmpty { Text(snippet.body).font(theme.typeface(13)).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading) }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if (kind == .image || kind == .files), let image = previewImage {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Text(snippet.body)
                    .font(kind == .code ? .system(size: 12, design: .monospaced) : theme.typeface(14))
                    .lineSpacing(4).lineLimit(kind == .code ? 10 : 8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if (clip.content?.value.unresolvedImages ?? 0) > 0 {
                Text(L10n.tr("Фото переданы ссылками")).font(.system(size: 9)).foregroundStyle(.orange).lineLimit(1)
            }
            HStack {
                VStack(alignment:.leading,spacing:2) {
                    if let originLabel { Text(originLabel).lineLimit(1).help(originLabel) }
                    if let panelState {
                        CardRelativeDate(clock: panelState.dates, date: clip.lastUsed).lineLimit(1)
                    } else {
                        Text(clip.lastUsed, style: .relative).lineLimit(1)
                    }
                }
                Spacer()
                if nextInQueue {
                    Text(L10n.tr("Далее")).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 5).foregroundStyle(Color.primary)
                        .background(style.accent.opacity(0.13), in: Capsule())
                        .layoutPriority(1).accessibilityHidden(true)
                }
                if index < 9 { Text(slotHint ?? "⌘\(index + 1)").fixedSize() }
            }.font(.system(size: 10))
                .foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.78))
        }.padding(cardWidth < 160 ? 12 : 16).frame(width: cardWidth).frame(maxHeight: .infinity)
            .background(style.surface, in: RoundedRectangle(cornerRadius: theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).strokeBorder(
                selected ? style.accent.opacity(theme == .system && !style.increased ? 0.8 : 1) : style.border,
                lineWidth: selected ? (style.increased ? 3 : 2) : (style.increased ? 1 : 0.7)))
            .onHover { hovered = $0 }
            .task(id:clip.id.uuidString + ":" + (clip.content?.value.fingerprint ?? "")) {
                previewImage = nil
                guard let content = clip.content?.value, content.hasImages || content.kind == .files else { return }
                let image = await ClipThumbnail.image(id:clip.id,content:content)
                guard !Task.isCancelled else { return }; previewImage = image
            }
            .accessibilityElement(children: .contain).accessibilityLabel(searchQuery.isEmpty ? snippet.accessibleName(kind) : L10n.tr("Поиск"))
            .accessibilityValue(nextInQueue ? L10n.tr("Далее") : "")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
