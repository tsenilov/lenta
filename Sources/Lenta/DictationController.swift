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

    func recognize(_ samples: [Float], rate: Double) throws -> String {
        try Task.checkCancellation()
        return try core.transcribe(DictationRecorder.convert(samples, rate: rate))
    }
}

@MainActor final class DictationController: NSObject, ObservableObject, NSWindowDelegate {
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
    private var pending: Task<Void, Never>?
    private var timer: Timer?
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
        escape.action = { [weak self] in self?.stopForPrivacy() }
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
        timer?.invalidate()
        timer = nil
        _ = recorder?.stop()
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

    static func sessionAllowsDictation(_ session: [String: Any]?) -> Bool {
        guard let session else { return false }
        return session[kCGSessionOnConsoleKey as String] as? Bool == true
            && session[kCGSessionLoginDoneKey as String] as? Bool == true
            && session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    private func checkSession() -> Bool {
        if Self.sessionAllowsDictation(CGSessionCopyCurrentDictionary() as? [String: Any]) { return true }
        stopForPrivacy()
        return false
    }

    private func toggle() {
        guard enabled, checkSession() else { return }
        if recorder != nil { finish(); return }
        guard !busy else { return }
        if let result {
            NSApp.activate()
            if result.isMiniaturized { result.deminiaturize(nil) }
            result.makeKeyAndOrderFront(nil)
            return
        }
        stopForPrivacy()
        do { try escape.register(KeyBinding(code: UInt16(kVK_Escape), modifiers: 0, key: "Esc")) }
        catch { showError(error.localizedDescription); return }
        destination = DictationDestination.current()
        busy = true
        pending = Task {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled, checkSession() else { return }
            guard granted else { showError(L10n.tr("Нет доступа к микрофону.")); return }
            let audio = DictationRecorder()
            do { try audio.start() } catch { showError(L10n.tr("Микрофон недоступен.")); return }
            recorder = audio
            indicate(L10n.tr("Идёт запись") + " · Esc", recording: true)
            let limit = Timer(timeInterval: 60, target: self, selector: #selector(limitReached(_:)), userInfo: nil, repeats: false)
            timer = limit
            RunLoop.main.add(limit, forMode: .common)
        }
    }

    @objc private func limitReached(_ source: Timer) {
        if timer === source { finish() }
    }

    private func finish() {
        guard checkSession(), let recorder, let decoder else { return }
        timer?.invalidate()
        timer = nil
        let (samples, rate) = recorder.stop()
        self.recorder = nil
        indicate(L10n.tr("Распознавание текста…") + " · Esc")
        pending = Task {
            let text = try? await decoder.recognize(samples, rate: rate)
            guard !Task.isCancelled, checkSession() else { return }
            guard let text, !text.isEmpty else { showError(L10n.tr("Не удалось распознать речь.")); return }
            let target = destination
            let inserted = target?.insert(text) == true
            if inserted, let target { onInsert?(text, target.pid) }
            stopForPrivacy()
            if !inserted { preview(text) }
        }
    }

    private func indicate(_ message: String, recording: Bool = false) {
        status = message
        hud.show(recording: recording, field: destination?.field, label: message)
    }

    private func showError(_ message: String) {
        stopForPrivacy()
        indicate(message)
        pending = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            hud.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === result else { return }
        (window.contentView as? NSScrollView)?.documentView = nil
        result = nil
    }

    private func preview(_ text: String) {
        let w = makeTranscript(text)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    func makeTranscript(_ text: String) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 180),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.isExcludedFromWindowsMenu = true
        w.title = L10n.tr("Диктовка")
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isRichText = false
            view.isAutomaticTextReplacementEnabled = false
            view.isAutomaticSpellingCorrectionEnabled = false
            view.string = text
        }
        w.contentView = scroll
        w.center()
        w.delegate = self
        result = w
        return w
    }
}
