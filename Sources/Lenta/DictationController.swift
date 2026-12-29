import AppKit
import AVFoundation
import Carbon
import Combine
import LentaCore

private actor SpeechDecoder {
    private let core: DictationEngine
    init(model: URL, vad: URL, language: String) throws {
        core = try DictationEngine(model: model, vad: vad, language: language)
    }

    func makeStream() throws -> DictationStream { try core.makeStream() }

    func recognize(_ audio: DictationRecorder) async throws -> String {
        try await core.recognize(audio)
    }
}

@MainActor final class DictationController: NSObject, ObservableObject, NSWindowDelegate, NSTextViewDelegate {
    static let shared = DictationController(defaults: .standard)
    @Published private(set) var enabled = false
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var language = "ru"
    @Published private(set) var useF5 = false
    var languages: [String] { DictationModels.languages }

    private let defaults: UserDefaults
    // Only an interrupted local startup may resume. Never replay a download,
    // microphone request, recording, insertion or window presentation.
    private var restoringLanguage: String?
    private var trigger: HotKey?
    private let escape = HotKey(id: 7)
    private var decoder: SpeechDecoder?
    private var destination: DictationDestination?
    private var recorder: DictationRecorder?
    private var partialTask: Task<Void, Never>?
    private var recognition: Task<String, Error>?
    private var captureTask: Task<Void, Never>?
    private var draft = DictationDraft()
    private var supportsPreview = false
    private var writingPreview = false
    private var pending: Task<Void, Never>?
    private var recipientPID: pid_t?
    private var recipientMonitor: AnyCancellable?
    private var starting = false
    private var sessionTimer: Timer?
    private var recordingLimit: Timer?
    private let hud = DictationHUD()
    private let microphone = DictationKeyLease()
    private var extraF5: HotKey?
    @Published private(set) var keyUnavailable = false
    var onInsert: ((String, pid_t) -> Void)?
    private var result: NSWindow?

    static func defaultLanguage(for language: L10n.Language) -> String {
        switch language {
        case .ptBR: return "pt"
        case .nb: return "no-Bokmål"
        default: return DictationModels.languages.contains(language.rawValue) ? language.rawValue : "en"
        }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        super.init()
        if let saved = defaults.string(forKey: "dictation.language"), languages.contains(saved) {
            language = saved
        } else {
            language = Self.defaultLanguage(for: L10n.language)
        }
        useF5 = defaults.object(forKey: "dictation.useF5") as? Bool ?? true
        escape.action = { [weak self] in self?.finishFromEscape() }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(privacy(_:)), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(privacy(_:)),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil, suspensionBehavior: .deliverImmediately)
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake(_:)), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(wake(_:)),
            name: Notification.Name("com.apple.screenIsUnlocked"), object: nil, suspensionBehavior: .deliverImmediately)
        if defaults.bool(forKey: "dictation.enabled") { prepare(language, download: false) }
    }

    func setEnabled(_ value: Bool) {
        if !value {
            shutdown()
            defaults.set(false, forKey: "dictation.enabled")
        } else if !enabled && !busy {
            prepare(language, download: true)
        }
    }

    func selectLanguage(_ code: String) {
        guard !busy, languages.contains(code), code != language else { return }
        if enabled {
            prepare(code, download: true)
        } else {
            restoringLanguage = nil
            language = code
            defaults.set(code, forKey: "dictation.language")
            status = ""
        }
    }

    private func register(_ f5: Bool) throws {
        if f5, let existing = extraF5 {
            trigger?.unregister()
            trigger = existing
            extraF5 = nil
            return
        }
        let key = HotKey(id: f5 ? 8 : 6)
        key.action = { [weak self] in self?.toggle() }
        try key.register(Self.binding(f5))
        if !f5 { extraF5 = trigger }
        trigger = key
    }

    private func enableMicrophoneKey() {
        guard enabled, Self.sessionAllowsDictation(CGSessionCopyCurrentDictionary() as? [String: Any]) else { return }
        if !useF5 && extraF5 == nil {
            let f5 = HotKey(id: 8)
            f5.action = { [weak self] in self?.toggle() }
            do { try f5.register(Self.binding(true)) } catch { keyUnavailable = true; return }
            extraF5 = f5
        }
        microphone.start { [weak self] success in
            guard let self else { return }
            self.keyUnavailable = !success
            if !success {
                self.extraF5?.unregister()
                self.extraF5 = nil
            }
        }
    }

    static func binding(_ f5: Bool) -> KeyBinding {
        f5 ? KeyBinding(code: UInt16(kVK_F5), modifiers: 0, key: "F5")
           : KeyBinding(code: UInt16(kVK_ANSI_D), modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue, key: "D")
    }

    func setUseF5(_ value: Bool) {
        guard !busy, value != useF5 else { return }
        if enabled {
            do { try register(value) } catch { status = error.localizedDescription; return }
        }
        useF5 = value
        defaults.set(value, forKey: "dictation.useF5")
        if enabled { enableMicrophoneKey() }
        status = ""
    }

    private func prepare(_ code: String, download: Bool) {
        stopForPrivacy()
        restoringLanguage = download ? nil : code
        busy = true
        status = L10n.tr("Загрузка…")
        pending = Task {
            defer {
                if !Task.isCancelled {
                    restoringLanguage = nil
                    busy = false
                    pending = nil
                }
            }
            do {
                let paths = try await DictationModels.prepare(code, download: download)
                try Task.checkCancellation()
                let next = try await Task.detached(priority: .userInitiated) {
                    try SpeechDecoder(model: paths.model, vad: paths.vad, language: code)
                }.value
                try Task.checkCancellation()
                if trigger == nil {
                    do { try register(useF5) } catch { status = error.localizedDescription; return }
                }
                decoder = next
                language = code
                enabled = true
                enableMicrophoneKey()
                defaults.set(code, forKey: "dictation.language")
                defaults.set(true, forKey: "dictation.enabled")
                status = ""
            } catch {
                if !Task.isCancelled { status = L10n.tr("Не удалось загрузить модель.") }
            }
        }
    }

    @objc private func privacy(_ notification: Notification) {
        microphone.stop()
        stopForPrivacy()
    }

    @objc private func wake(_ notification: Notification) {
        enableMicrophoneKey()
        resumeLocalPreparation(session: CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    func resumeLocalPreparation(session: [String: Any]?) {
        guard let code = restoringLanguage, !busy, !enabled,
              defaults.bool(forKey: "dictation.enabled"), Self.sessionAllowsDictation(session) else { return }
        prepare(code, download: false)
    }

    func shutdown() {
        microphone.stop()
        extraF5?.unregister()
        extraF5 = nil
        keyUnavailable = false
        restoringLanguage = nil
        stopForPrivacy()
        result?.close()
        result = nil
        trigger?.unregister()
        trigger = nil
        decoder = nil
        enabled = false
    }

    func stopForPrivacy() {
        pending?.cancel()
        pending = nil
        starting = false
        recipientPID = nil
        recipientMonitor = nil
        sessionTimer?.invalidate()
        sessionTimer = nil
        recordingLimit?.invalidate()
        recordingLimit = nil
        captureTask?.cancel()
        captureTask = nil
        recognition?.cancel()
        recognition = nil
        partialTask?.cancel()
        partialTask = nil
        draft = DictationDraft()
        supportsPreview = false
        writingPreview = false
        recorder?.stop()
        recorder = nil
        destination = nil
        escape.unregister()
        hud.close()
        // Preserve manual edits in memory. Only the next explicit shortcut
        // may show this window again, after checking the active session.
        result?.orderOut(nil)
        busy = false
        status = ""
    }

    private func finishFromEscape() {
        // Escape and the microphone key finish the same recording. A second
        // press while decoding must not cancel an already pending insertion.
        if starting { stopForPrivacy() }
        else if recorder != nil { finish() }
    }

    static func sessionAllowsDictation(_ session: [String: Any]?) -> Bool {
        guard let session else { return false }
        // An unlocked session may omit this key. An unreadable flag cannot
        // establish that it is safe to record or reveal the transcript.
        if let locked = session["CGSSessionScreenIsLocked"], locked as? Bool != false { return false }
        return session[kCGSessionOnConsoleKey as String] as? Bool == true
            && session[kCGSessionLoginDoneKey as String] as? Bool == true
    }

    private func checkSession() -> Bool {
        if Self.sessionAllowsDictation(CGSessionCopyCurrentDictionary() as? [String: Any]) { return true }
        stopForPrivacy()
        return false
    }

    private func toggle() {
        guard enabled, checkSession() else { return }
        if starting { stopForPrivacy(); return }
        if recorder != nil { finish(); return }
        guard !busy, let decoder else { return }
        if let result {
            pending?.cancel()
            pending = nil
            hud.close()
            status = ""
            showTranscript(result)
            return
        }
        stopForPrivacy()
        do { try escape.register(KeyBinding(code: UInt16(kVK_Escape), modifiers: 0, key: "Esc")) }
        catch { showError(error.localizedDescription); return }
        busy = true
        starting = true
        let originalPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        recipientPID = originalPID
        if let originalPID {
            recipientMonitor = NSWorkspace.shared.notificationCenter
                .publisher(for: NSWorkspace.didActivateApplicationNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] notification in
                    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    if self?.recipientPID == originalPID, app?.processIdentifier != originalPID { self?.leaveRecipient() }
                }
        }
        // A slow AX tree must not cost the first syllables. Start the lookup
        // immediately, pin it to this app, and accept its result only once.
        if let originalPID {
            captureTask = Task.detached(priority: .userInitiated) { [weak self] in
                let field = await DictationDestination.capture(expectedPID: originalPID)
                guard !Task.isCancelled, let field else { return }
                let preview = field.canPreviewInline()
                await self?.receive(field, preview: preview)
            }
        }
        pending = Task {
            guard !Task.isCancelled, checkSession() else { return }
            let granted: Bool
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: granted = true
            case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .audio)
            default: granted = false
            }
            guard !Task.isCancelled, checkSession() else { return }
            guard granted else { showError(L10n.tr("Нет доступа к микрофону.")); return }
            let audio = DictationRecorder()
            do { try audio.start() } catch { showError(L10n.tr("Микрофон недоступен.")); return }
            starting = false
            recorder = audio
            guard checkSession() else { return }
            recognition = Task { try await decoder.recognize(audio) }
            // A missed lock notification must also stop a silent recording.
            let watchdog = Timer(timeInterval: 0.5, target: self, selector: #selector(checkRecordingSession(_:)),
                                 userInfo: nil, repeats: true)
            watchdog.tolerance = 0.1
            sessionTimer = watchdog
            RunLoop.main.add(watchdog, forMode: .common)
            // Bound an accidentally unattended recording. Use the same
            // finalization as the microphone key, including recovery.
            let limit = Timer(timeInterval: 10 * 60, target: self, selector: #selector(limitReached(_:)),
                              userInfo: nil, repeats: false)
            recordingLimit = limit
            RunLoop.main.add(limit, forMode: .common)
            if !recipientIsActive { leaveRecipient() }
            startPreviewIfNeeded()
            indicate(L10n.tr("Идёт запись") + " · Esc", recording: true)
        }
    }

    private func receive(_ field: DictationDestination, preview: Bool) {
        guard !Task.isCancelled, field.pid == recipientPID, checkSession() else { return }
        guard recipientIsActive else { leaveRecipient(); return }
        destination = field
        supportsPreview = preview
        startPreviewIfNeeded()
        if recorder != nil { hud.follow(field.field) }
    }

    private var recipientIsActive: Bool {
        guard let recipientPID else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == recipientPID
    }

    // A round trip through another app invalidates the old selection too.
    // Keep recording for manual recovery, but stop displaying words across apps.
    private func leaveRecipient() {
        guard recipientMonitor != nil else { return }
        recipientPID = nil
        recipientMonitor = nil
        captureTask?.cancel()
        captureTask = nil
        partialTask?.cancel()
        writingPreview = false
        destination = nil
        if !status.isEmpty {
            hud.show(phase: recorder != nil ? .recording : .processing, field: nil, label: status)
        }
    }

    // The recorder buffers the first samples while AX resolves the field.
    // Avoid a second decoder entirely when no live preview can be displayed.
    private func startPreviewIfNeeded() {
        guard supportsPreview, destination != nil, let audio = recorder,
              partialTask == nil, let decoder else { return }
        partialTask = Task { [weak self] in
            do {
                let stream = try await decoder.makeStream()
                var next = ContinuousClock.now
                while !Task.isCancelled, self?.recorder === audio {
                    try await Task.sleep(until: next, clock: .continuous)
                    next = .now.advanced(by: .milliseconds(100))
                    guard let (samples, rate) = audio.takePreview(),
                          let words = try await stream.push(samples, rate: rate) else { continue }
                    guard !Task.isCancelled, let self, self.recorder === audio, self.checkSession() else { return }
                    guard self.recipientIsActive else { self.leaveRecipient(); return }
                    guard let target = self.destination, self.draft.observe(words) else { continue }
                    let previous = self.draft.confirmed
                    self.writingPreview = true
                    let confirmed = await target.updateDraft(from: previous, to: words) {
                        !Task.isCancelled && self.destination != nil && self.recipientIsActive && self.checkSession()
                    }
                    guard !Task.isCancelled else { return }
                    self.writingPreview = false
                    self.draft.completeWrite(confirmed)
                    guard confirmed else {
                        if !target.stillFocused { self.leaveRecipient() }
                        return
                    }
                    if self.recorder === audio, self.recipientIsActive { self.hud.follow(target.field) }
                }
            } catch {
                // A failed preview must not interrupt capture or final recognition.
            }
        }
    }

    @objc private func checkRecordingSession(_ source: Timer) {
        guard sessionTimer === source, checkSession() else { return }
        if !recipientIsActive { leaveRecipient() }
        if recorder?.failed == true { finish() }
    }

    @objc private func limitReached(_ source: Timer) {
        if recordingLimit === source { finish() }
    }

    private func finish() {
        guard checkSession(), let recorder, let recognition else { return }
        recordingLimit?.invalidate()
        recordingLimit = nil
        // Let an already dispatched write settle before deciding what the
        // final recognition is allowed to replace. Never start a new one.
        let preview = partialTask
        if !writingPreview { preview?.cancel() }
        recorder.stop()
        self.recorder = nil
        if !recipientIsActive { leaveRecipient() }
        indicate(L10n.tr("Распознавание текста…"), processing: true)
        pending = Task {
            let text = try? await recognition.value
            guard !Task.isCancelled else { return }
            await captureTask?.value
            guard !Task.isCancelled else { return }
            if writingPreview { await preview?.value }
            guard !Task.isCancelled, checkSession() else { return }
            partialTask = nil
            guard let text, !text.isEmpty else {
                let draft = self.draft.lastNonempty
                if draft.isEmpty { showError(L10n.tr("Не удалось распознать речь.")) }
                else { recover(draft, title: L10n.tr("Черновик диктовки")) }
                return
            }
            guard !recorder.failed else {
                recover(text, title: L10n.tr("Черновик диктовки"))
                return
            }
            let target = destination
            let active: @MainActor () -> Bool = {
                // Focus may move while an AX read is blocking the main actor,
                // before the activation notification reaches the monitor.
                guard !Task.isCancelled, self.destination != nil, self.checkSession() else { return false }
                guard self.recipientIsActive else { self.leaveRecipient(); return false }
                return true
            }
            let inserted: Bool
            if draft.interrupted { inserted = false }
            else if !draft.confirmed.isEmpty {
                inserted = await target?.updateDraft(from: draft.confirmed, to: text, sessionActive: active) == true
            } else {
                inserted = await target?.insert(text, sessionActive: active) == true
            }
            guard !Task.isCancelled, checkSession() else { return }
            if inserted, let target {
                onInsert?(text, target.pid)
                stopForPrivacy()
            } else {
                recover(text, title: target == nil ? L10n.tr("Текст для вставки") : L10n.tr("Проверьте вставку"))
            }
        }
    }

    private func indicate(_ message: String, recording: Bool = false, processing: Bool = false) {
        status = message
        hud.show(phase: recording ? .recording : processing ? .processing : .message, field: destination?.field, label: message)
    }

    private func showError(_ message: String) {
        stopForPrivacy()
        showNotice(message)
    }

    private func showNotice(_ message: String) {
        indicate(message)
        pending = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            hud.close()
            status = ""
            pending = nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === result else { return }
        (window.contentView as? NSScrollView)?.documentView = nil
        result = nil
    }

    private func recover(_ text: String, title: String) {
        let originalPID = recipientPID
        let lostField = destination?.stillFocused == false
        stopForPrivacy()
        let w = makeTranscript(text, title: title)
        // AX requests and creating the editor can run before an activation
        // notification gets delivered. Check the actual focus one last time.
        guard checkSession() else { return }
        if lostField || originalPID == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier != originalPID {
            // Do not steal focus or reveal the draft in a different application.
            let key = useF5 ? "F5" : "⌃⌥D"
            showNotice(L10n.tr("Открыть текст · {0}", arguments: [key]))
        } else {
            showTranscript(w)
        }
    }

    private func showTranscript(_ w: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        if let editor = (w.contentView as? NSScrollView)?.documentView as? NSTextView {
            w.makeFirstResponder(editor)
        }
    }

    @objc private func copyTranscript(_ sender: NSButton) {
        guard checkSession(), let window = result, sender.window === window,
              let editor = (window.contentView as? NSScrollView)?.documentView as? NSTextView,
              !editor.string.isEmpty else { return }
        editor.selectAll(nil)
        editor.copy(nil)
    }

    func textDidChange(_ notification: Notification) {
        guard let editor = notification.object as? NSTextView, let window = result,
              editor.window === window,
              let copy = window.titlebarAccessoryViewControllers.first?.view as? NSButton else { return }
        copy.isEnabled = !editor.string.isEmpty
    }

    func makeTranscript(_ text: String, title: String = L10n.tr("Текст для вставки")) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 180),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.isExcludedFromWindowsMenu = true
        w.title = title
        w.level = .floating
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.sharingType = .none
        let copy = NSButton(title: L10n.tr("Скопировать"), target: self, action: #selector(copyTranscript(_:)))
        copy.bezelStyle = .accessoryBarAction
        copy.sizeToFit()
        copy.isEnabled = !text.isEmpty
        let titleWidth = (title as NSString).size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 13)]).width
        let width = min(560, max(340, ceil(titleWidth) + 2 * max(72, copy.frame.width) + 28))
        w.contentMinSize = NSSize(width: width, height: 110)
        if width > 440 { w.setContentSize(NSSize(width: width, height: 180)) }
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        accessory.view = copy
        w.addTitlebarAccessoryViewController(accessory)
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isRichText = false
            view.font = .systemFont(ofSize: 15)
            view.textContainerInset = NSSize(width: 14, height: 16)
            view.allowsUndo = true
            view.isAutomaticTextReplacementEnabled = false
            view.isAutomaticSpellingCorrectionEnabled = false
            view.string = text
            view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            view.setAccessibilityLabel(L10n.tr("Диктовка"))
            view.delegate = self
        }
        w.contentView = scroll
        w.center()
        w.delegate = self
        result = w
        return w
    }
}

// A streaming decoder may retract its entire unstable tail. Never erase an
// editor on a transient empty event. Keep the last phrase for manual recovery
// if final decoding fails, but never auto-insert an unconfirmed partial.
struct DictationDraft {
    private(set) var lastNonempty = ""

    private(set) var confirmed = ""
    private(set) var interrupted = false

    mutating func observe(_ words: String) -> Bool {
        guard !interrupted, !words.isEmpty else { return false }
        lastNonempty = words
        return !confirmed.utf16.elementsEqual(words.utf16)
    }

    mutating func completeWrite(_ success: Bool) {
        guard !interrupted else { return }
        if success { confirmed = lastNonempty }
        else { interrupted = true }
    }
}
