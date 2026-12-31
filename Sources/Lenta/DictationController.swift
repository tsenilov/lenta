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

@MainActor final class DictationController: NSObject, ObservableObject {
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
    private var pending: Task<Void, Never>?
    private var recipient: (app: NSRunningApplication, pid: pid_t)?
    private var recipientMonitor: AnyCancellable?
    private var starting = false
    private var sessionTimer: Timer?
    private var recordingLimit: Timer?
    private let hud = DictationHUD()
    private let microphone = DictationKeyLease()
    private var extraF5: HotKey?
    enum KeyState: Equatable {
        case inactive, ready, waitingForSession, registrationFailed, failed(DictationKeyFailure)
        var canRetry: Bool {
            switch self {
            case .inactive, .ready: return false
            default: return true
            }
        }
    }
    @Published private(set) var keyState: KeyState = .inactive
    private var keyRetry: Task<Void, Never>?
    typealias HistoryWriter = @MainActor (String) -> Void
    var makeHistoryWriter: ((NSRunningApplication) -> HistoryWriter?)?
    private var historyWriter: HistoryWriter?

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

    func retryMicrophoneKey() {
        guard !busy, keyState.canRetry else { return }
        status = ""
        enableMicrophoneKey()
    }

    private func retryKeyIfNeeded(_ failure: DictationKeyFailure, attempt: Int) {
        guard let delay = failure.retryDelay(attempt: attempt) else { return }
        keyRetry?.cancel()
        keyRetry = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.enableMicrophoneKey(attempt: attempt + 1)
        }
    }

    private func enableMicrophoneKey(attempt: Int = 0) {
        restoreKey(session: CGSessionCopyCurrentDictionary() as? [String: Any], attempt: attempt)
    }

    func restoreKey(session: [String: Any]?, attempt: Int = 0) {
        keyRetry?.cancel()
        keyRetry = nil
        guard enabled || (restoringLanguage != nil && !busy && defaults.bool(forKey: "dictation.enabled")) else { return }
        guard Self.sessionAllowsDictation(session) else {
            if trigger != nil { suspendKeys() }
            if attempt >= 2 { keyState = .waitingForSession }
            retryKeyIfNeeded(.unavailable, attempt: attempt)
            return
        }
        guard enabled else {
            keyState = .inactive
            resumeLocalPreparation(session: session)
            return
        }
        if trigger == nil {
            do { try register(useF5) } catch { keyState = .registrationFailed; return }
        }
        if !useF5 && extraF5 == nil {
            let f5 = HotKey(id: 8)
            f5.action = { [weak self] in self?.toggle() }
            do { try f5.register(Self.binding(true)) } catch { keyState = .failed(.shortcut); return }
            extraF5 = f5
        }
        var acknowledgedAt: ContinuousClock.Instant?
        microphone.start { [weak self] failure in
            guard let self, self.enabled else { return }
            if let failure {
                self.keyState = .failed(failure)
                // Bound a crash loop, but give a long-running helper a fresh budget.
                let stable = acknowledgedAt.map { $0.duration(to: .now) >= .seconds(30) } ?? false
                self.retryKeyIfNeeded(failure, attempt: stable ? 0 : attempt)
                self.extraF5?.unregister()
                self.extraF5 = nil
            } else {
                acknowledgedAt = .now
                self.keyState = .ready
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
        if !enabled {
            keyRetry?.cancel()
            keyRetry = nil
            keyState = .inactive
        }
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
        suspendKeys()
        stopForPrivacy()
    }

    // Drop the actual HotKey objects. An already queued Carbon handler
    // must not become eligible again when the next session registers F5.
    private func suspendKeys() {
        keyRetry?.cancel()
        keyRetry = nil
        microphone.stop()
        extraF5?.unregister()
        extraF5 = nil
        trigger?.unregister()
        trigger = nil
        keyState = .inactive
    }

    @objc private func wake(_ notification: Notification) {
        enableMicrophoneKey()
    }

    func resumeLocalPreparation(session: [String: Any]?) {
        guard let code = restoringLanguage, !busy, !enabled,
              defaults.bool(forKey: "dictation.enabled"), Self.sessionAllowsDictation(session) else { return }
        prepare(code, download: false)
    }

    func shutdown() {
        suspendKeys()
        restoringLanguage = nil
        stopForPrivacy()
        decoder = nil
        enabled = false
    }

    func stopForPrivacy() {
        pending?.cancel()
        pending = nil
        starting = false
        historyWriter = nil
        recipient = nil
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
        recorder?.stop()
        recorder = nil
        destination = nil
        escape.unregister()
        hud.close()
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
        if !IsSecureEventInputEnabled(),
           Self.sessionAllowsDictation(CGSessionCopyCurrentDictionary() as? [String: Any]) { return true }
        stopForPrivacy()
        return false
    }

    private func toggle() {
        guard enabled, checkSession() else { return }
        if starting { stopForPrivacy(); return }
        if recorder != nil { finish(); return }
        guard !busy, let decoder, let source = NSWorkspace.shared.frontmostApplication,
              source.processIdentifier > 0, !source.isTerminated else { return }
        let originalPID = source.processIdentifier
        stopForPrivacy()
        do { try escape.register(KeyBinding(code: UInt16(kVK_Escape), modifiers: 0, key: "Esc")) }
        catch { showError(error.localizedDescription); return }
        busy = true
        starting = true
        // Keep the original application for history exclusions even after
        // leaving its editor. Never retarget insertion to the new app.
        beginHistory(source, secure: IsSecureEventInputEnabled())
        pending = Task {
            guard !Task.isCancelled, checkSession() else { return }
            let granted: Bool
            let authorization = AVCaptureDevice.authorizationStatus(for: .audio)
            switch authorization {
            case .authorized: granted = true
            case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .audio)
            default: granted = false
            }
            guard !Task.isCancelled, checkSession() else { return }
            guard granted else { showError(L10n.tr("Нет доступа к микрофону.")); return }
            // The permission dialog can temporarily become frontmost. Wait
            // for it to dismiss before watching activations or opening the mic.
            if authorization == .notDetermined {
                for _ in 0..<10 {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == originalPID { break }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                guard !Task.isCancelled, checkSession() else { return }
            }
            guard let current = NSWorkspace.shared.frontmostApplication, current == source,
                  current.processIdentifier == originalPID, !source.isTerminated else {
                stopForPrivacy()
                return
            }
            captureDestination(originalPID)
            let audio = DictationRecorder()
            do { try audio.start() } catch { showError(L10n.tr("Микрофон недоступен.")); return }
            monitorRecording(audio, source: source, pid: originalPID, recognition: Task { try await decoder.recognize(audio) })
            guard checkSession() else { return }
            applicationChanged(NSWorkspace.shared.frontmostApplication)
            guard recorder === audio else { return }
            startPreviewIfNeeded()
            indicate(L10n.tr("Идёт запись") + " · Esc", recording: true)
        }
    }

    private func captureDestination(_ originalPID: pid_t) {
        // A slow AX tree must not cost the first syllables. Start the lookup
        // immediately, pin it to this app, and accept its result only once.
        captureTask = Task.detached(priority: .userInitiated) { [weak self] in
            let field = await DictationDestination.capture(expectedPID: originalPID) { [weak self] in
                guard !Task.isCancelled else { return }
                self?.stopForPrivacy()
            }
            guard !Task.isCancelled, let field else { return }
            let preview = field.canPreviewInline()
            await self?.receive(field, preview: preview)
        }
    }

    func monitorRecording(_ audio: DictationRecorder, source: NSRunningApplication, pid: pid_t,
                          recognition: Task<String, Error>) {
        starting = false
        recorder = audio
        self.recognition = recognition
        recipient = (source, pid)
        let center = NSWorkspace.shared.notificationCenter
        recipientMonitor = center.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .merge(with: center.publisher(for: NSWorkspace.didTerminateApplicationNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, self.recognition == recognition else { return }
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self.applicationChanged(app, terminated: notification.name == NSWorkspace.didTerminateApplicationNotification)
            }
        // A missed lock notification must also stop a silent recording.
        let watchdog = Timer(timeInterval: 0.5, target: self, selector: #selector(checkRecordingSession(_:)),
                             userInfo: nil, repeats: true)
        watchdog.tolerance = 0.1
        sessionTimer = watchdog
        RunLoop.main.add(watchdog, forMode: .common)
        // Bound an accidentally unattended recording. Use the same
        // finalization as the microphone key, including history.
        let limit = Timer(timeInterval: 10 * 60, target: self, selector: #selector(limitReached(_:)),
                          userInfo: nil, repeats: false)
        recordingLimit = limit
        RunLoop.main.add(limit, forMode: .common)
    }

    private func receive(_ field: DictationDestination, preview: Bool) {
        guard !Task.isCancelled, field.pid == recipient?.pid, checkSession() else { return }
        guard recipientIsActive else { return }
        destination = field
        supportsPreview = preview
        startPreviewIfNeeded()
        if recorder != nil { hud.follow(field.field) }
    }

    enum RecipientState: Equatable {
        case active, unknown, departed

        static func evaluate(originalPID: pid_t, sourcePID: pid_t, terminated: Bool,
                             foregroundPID: pid_t?, sameProcess: Bool) -> Self {
            guard !terminated, sourcePID == originalPID else { return .departed }
            guard let foregroundPID, foregroundPID > 0 else { return .unknown }
            return foregroundPID == originalPID && sameProcess ? .active : .departed
        }
    }

    // Keep both identities. A PID may be reused, and an application
    // object can acquire a different PID after automatic termination.
    private func recipientState(_ foreground: NSRunningApplication?) -> RecipientState {
        guard let recipient else { return .unknown }
        return .evaluate(originalPID: recipient.pid, sourcePID: recipient.app.processIdentifier,
                         terminated: recipient.app.isTerminated, foregroundPID: foreground?.processIdentifier,
                         sameProcess: foreground == recipient.app)
    }

    private var recipientIsActive: Bool {
        recipientState(NSWorkspace.shared.frontmostApplication) == .active
    }

    // A didActivate event is evidence even on a quick round trip. A
    // missing foreground app alone must not end a live recording.
    func applicationChanged(_ app: NSRunningApplication?, terminated: Bool = false) {
        guard let recipient else { return }
        let departed = terminated ? app == recipient.app : recipientState(app) == .departed
        guard departed, checkSession() else { return }
        detachRecipient()
        if recorder != nil { finish() }
    }

    private func detachRecipient() {
        escape.unregister()
        recipient = nil
        recipientMonitor = nil
        // Let an in-flight AX security check finish before saving history.
        // receive() rejects any late destination after the PID was cleared.
        partialTask?.cancel()
        destination = nil
        supportsPreview = false
        hud.close()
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
                    guard let (samples, rate) = try audio.takePreview() else { continue }
                    let words = try await stream.push(samples, rate: rate)
                    guard !Task.isCancelled, let self, self.recorder === audio else { return }
                    guard words != nil || self.draft.readyToSettle() else { continue }
                    guard self.checkSession() else { return }
                    guard self.recipientIsActive else { continue }
                    guard let target = self.destination else { continue }
                    let displayed = words.map {
                        target.previewText(DictationFormatting.previewPrefix($0, language: self.language),
                                           confirmed: self.draft.confirmed)
                    }
                    guard self.draft.observe(words, preview: displayed, web: target.webEditor,
                                            language: self.language, modifiersHeld: DictationDestination.modifiersHeld),
                          let preview = self.draft.pendingPreview else { continue }
                    let previous = self.draft.confirmed
                    let result = await target.updatePreview(from: previous, to: preview,
                                                            shouldStart: { self.recorder === audio }) {
                        !Task.isCancelled && self.destination != nil && self.recipientIsActive && self.checkSession()
                    }
                    guard !Task.isCancelled else { return }
                    self.draft.completeWrite(result)
                    guard result != .interrupted else {
                        if !target.stillFocused { self.destination = nil }
                        return
                    }
                    if result == .confirmed, self.recorder === audio, self.recipientIsActive { self.hud.follow(target.field) }
                }
            } catch {
                // A failed preview must not interrupt capture or final recognition.
            }
        }
    }

    @objc private func checkRecordingSession(_ source: Timer) {
        guard sessionTimer === source, checkSession() else { return }
        applicationChanged(NSWorkspace.shared.frontmostApplication)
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
        let preview = draft.pendingPreview == nil ? nil : partialTask
        if preview == nil { partialTask?.cancel() }
        recorder.stop()
        self.recorder = nil
        let processing = L10n.tr("Распознавание текста…")
        if recipientIsActive {
            indicate(processing, processing: true)
        } else {
            detachRecipient()
            status = processing
        }
        pending = Task {
            let text = try? await recognition.value
            guard !Task.isCancelled else { return }
            await captureTask?.value
            guard !Task.isCancelled else { return }
            await preview?.value
            guard !Task.isCancelled, checkSession() else { return }
            partialTask = nil
            guard let text, DictationFormatting.isStandaloneBreak(text) ||
                    text.contains(where: { !$0.isWhitespace }) else {
                completeInterrupted(self.draft.lastNonempty, failed: recorder.failed)
                return
            }
            guard !recorder.failed else {
                completeInterrupted(text)
                return
            }
            let target = destination
            let active: @MainActor () -> Bool = {
                // Focus may move while an AX read is blocking the main actor,
                // before the activation notification reaches the monitor.
                guard !Task.isCancelled, self.destination != nil, self.checkSession() else { return false }
                guard self.recipientIsActive else { self.detachRecipient(); return false }
                return true
            }
            // A missing acknowledgement can mean the editor already
            // accepted the text. Do not retry or take focus to show a copy.
            var confirmed = false
            if let target, !draft.interrupted, active(), let insertion = target.finalText(text) {
                if draft.confirmed.isEmpty {
                    confirmed = await target.insert(insertion, sessionActive: active)
                } else {
                    confirmed = await target.updateDraft(from: draft.confirmed, to: insertion, sessionActive: active)
                }
            }
            guard !Task.isCancelled, checkSession() else { return }
            complete(text, insertionConfirmed: confirmed)
        }
    }

    func beginHistory(_ source: NSRunningApplication?, secure: Bool) {
        historyWriter = secure ? nil : source.flatMap { makeHistoryWriter?($0) }
    }

    // Only the settings status may outlive an interrupted recording.
    // Do not reopen an editor, retry insertion or expose the transcript.
    func completeInterrupted(_ partial: String, failed: Bool = true) {
        complete(partial)
        status = failed && partial.contains(where: { !$0.isWhitespace })
            ? L10n.tr("Диктовка прервалась. Проверьте текст.")
            : L10n.tr("Не удалось распознать речь.")
    }

    func complete(_ text: String, insertionConfirmed: Bool) {
        complete(text)
        if !insertionConfirmed {
            status = L10n.tr("Не удалось подтвердить вставку. Проверьте результат перед повтором.")
        }
    }

    func complete(_ text: String) {
        defer { stopForPrivacy() }
        guard let writer = historyWriter, !IsSecureEventInputEnabled(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        historyWriter = nil
        writer(text)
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

}

// A streaming decoder may retract its entire unstable tail. Never erase an
// editor on a transient empty event. Keep the last phrase for history
// if final decoding fails, but never auto-insert an unconfirmed partial.
struct DictationDraft {
    private(set) var lastNonempty = ""
    private(set) var confirmed = ""
    private(set) var interrupted = false
    private var latest = ""
    private var initialAgreement: String?
    private var opening = [String]()
    private var revisedOpening: String?
    private var deferredOpening: String?
    private var retractedOpening = false
    private var beforeCommand: String?
    private var settleAt: ContinuousClock.Instant?
    private var confirmedSource = ""
    private var pending: (displayed: String, source: String)?
    var pendingPreview: String? { pending?.displayed }

    func readyToSettle(at now: ContinuousClock.Instant = .now) -> Bool {
        guard let settleAt else { return false }
        return now >= settleAt
    }

    // The stream only emits changes. A nil tick can settle the last word
    // during a pause, while an explicit empty event retracts it immediately.
    mutating func observe(_ words: String?, preview: String? = nil, web: Bool = false,
                          language: String = "", modifiersHeld: Bool = false,
                          now: ContinuousClock.Instant = .now) -> Bool {
        guard !interrupted, pending == nil else { return false }
        var candidate: String
        if let words {
            let previousWords = lastNonempty
            let hasText = words.contains { !$0.isWhitespace }
            if hasText { lastNonempty = words }
            let previous = latest
            latest = hasText ? (preview ?? words) : ""
            settleAt = nil
            beforeCommand = nil
            let waitedForOpening = deferredOpening != nil
            deferredOpening = nil
            revisedOpening = nil
            guard !latest.isEmpty else {
                opening = []
                initialAgreement = nil
                return false
            }
            let hasMore = latest.contains(where: \.isWhitespace)
            if confirmed.isEmpty {
                // The first result can already contain an entire speculative
                // sentence. Show its first word without automatic punctuation.
                var word = latest.prefix { !$0.isWhitespace }
                while let last = word.last, ".,!?;:…".contains(last) { word.removeLast() }
                candidate = String(word)
                // A long first guess can shrink before the next audio chunk.
                // Give it one update before committing to append-only web input.
                if web, !waitedForOpening, word.count >= 8, word.allSatisfy(\.isLetter) {
                    deferredOpening = candidate
                    // A following word gives the opening a boundary. Keep
                    // the longer guard for a lone, retractable first guess.
                    settleAt = now.advanced(by: .milliseconds(hasMore ? 400 : 600))
                    return false
                }
                initialAgreement = hasMore ? candidate : nil
                opening = hasMore ? Self.firstWords(latest) : []
            } else if latest.last == "\n", words.last == "\n",
                      let tail = Self.suffix(of: latest, after: confirmed),
                      tail == "\n" || (tail.count == 2 && tail.first.map { ".,!?;:…".contains($0) } == true) {
                // A spoken break after visible words is explicit. No need to
                // wait for another hypothesis about the following sentence.
                candidate = latest
            } else {
                let agreed = Self.agreedPrefix(previous, latest)
                revisedOpening = shorterOpening(in: agreed)
                // A speculative sentence can repeat before the decoder
                // corrects it. Release the second word if the two guesses
                // differ just beyond it. Compare the source because a web
                // preview may hide both punctuation and a trailing newline.
                if let initialAgreement {
                    if hasMore, latest.utf8.starts(with: confirmed.utf8) {
                        opening = Self.firstWords(latest)
                    }
                    self.initialAgreement = agreed
                    let revisedTail = agreed.last?.isLetter == true
                        && agreed.split(maxSplits: 2, whereSeparator: \.isWhitespace).count == 2
                        && !words.utf8.starts(with: previousWords.utf8)
                    candidate = revisedTail || revisedOpening != nil || canResumeOpening(agreed)
                        ? agreed : Self.agreedPrefix(initialAgreement, agreed)
                } else {
                    candidate = agreed
                }
            }
            // A rich editor hides a trailing break until we can append it
            // with text. If both raw results agree on the entire line,
            // a second word already delimits the first one on the new line.
            if web, !confirmed.isEmpty, previousWords.last == "\n",
               previous.utf8.elementsEqual(confirmed.utf8),
               let mark = Self.suffix(of: previousWords, after: confirmed),
               mark.count == 2, let first = mark.first, ".,!?;:…".contains(first),
               words.utf8.starts(with: previousWords.utf8),
               let continuation = Self.suffix(of: latest, after: previousWords),
               let space = continuation.firstIndex(of: " "),
               continuation[continuation.index(after: space)...].first?.isLetter == true {
                let word = continuation[..<space]
                if word.count >= 2, word.allSatisfy(\.isLetter),
                   words.utf8.starts(with: latest[..<space].utf8) {
                    candidate = String(latest[..<space])
                }
            }
            // Preserve the full hypothesis for the next comparison. A new
            // unrelated word should release its predecessor immediately.
            if let stop = DictationFormatting.commandBoundary(words, language: language) {
                let limit = web && !latest.utf8.starts(with: stop.utf8) ? DictationDestination.webPreview(stop) : stop
                if latest.utf8.starts(with: limit.utf8), latest.utf8.count > limit.utf8.count {
                    if candidate.utf8.starts(with: limit.utf8) { candidate = limit }
                    beforeCommand = limit
                }
            }
            if !candidate.utf8.elementsEqual(latest.utf8) {
                settleAt = now.advanced(by: .milliseconds(hasMore ? 700 : 350))
            }
        } else {
            guard readyToSettle(at: now), !modifiersHeld else { return false }
            if let deferredOpening {
                candidate = deferredOpening
                self.deferredOpening = nil
                let hasMore = latest.contains(where: \.isWhitespace)
                initialAgreement = hasMore ? candidate : nil
                opening = hasMore ? Self.firstWords(latest) : []
                settleAt = hasMore ? now.advanced(by: .milliseconds(700)) : nil
            } else if let beforeCommand {
                candidate = beforeCommand
                self.beforeCommand = nil
                settleAt = now.advanced(by: .milliseconds(350))
            } else {
                settleAt = nil
                candidate = latest
            }
        }
        if modifiersHeld {
            if settleAt == nil { settleAt = now.advanced(by: .milliseconds(100)) }
            return false
        }
        // A shared prefix can end at "!" even if the two individual guesses
        // both continue. Keep it until it can carry the next line in one edit.
        var stable = candidate[...]
        if web, !candidate.utf8.elementsEqual(latest.utf8) {
            while let last = stable.last, ".,!?;:… ".contains(last) { stable.removeLast() }
        }
        // A multiline web event cannot start with a space. Append the
        // words without selecting anything, then let the existing preview
        // loop recheck focus and ownership for the punctuation plus break.
        if web, stable.utf8.contains(10), let growth = Self.suffix(of: String(stable), after: confirmed),
           growth.first == " ", let line = growth.firstIndex(of: "\n") {
            let mark = growth.index(before: line)
            if ".,!?;:…".contains(growth[mark]), growth[..<mark].contains(where: { !$0.isWhitespace }) {
                stable = growth.base[..<mark]
                if settleAt == nil { settleAt = now.advanced(by: .milliseconds(100)) }
            }
        }
        // Chromium can leave a selection spanning two paragraphs when the
        // final edit has to remove part of the very first word. In this rare
        // case keep appending words and commit the break with that edit.
        if web, revisedOpening != nil { retractedOpening = true }
        let source = retractedOpening ? DictationDestination.webPreview(String(stable)) : String(stable)
        guard !source.isEmpty, let next = extendingPreview(source) else { return false }
        pending = (next, source)
        return true
    }

    private static func agreedPrefix(_ previous: String, _ current: String) -> String {
        let common = current.commonPrefix(with: previous, options: .literal)
        guard !common.isEmpty, let rest = suffix(of: current, after: common),
              let prior = suffix(of: previous, after: common) else { return "" }
        // Never send the shared letters of two different guesses for a
        // word. Scripts without spaces can advance by complete graphemes.
        func atBoundary(_ tail: Substring) -> Bool {
            guard let first = tail.first else { return true }
            return first.isWhitespace || first.isPunctuation
        }
        if atBoundary(rest) && atBoundary(prior) { return common }
        if let boundary = common.lastIndex(where: \.isWhitespace) {
            return String(common[..<boundary])
        }
        return prior.isEmpty ? common : ""
    }

    private static func suffix(of text: String, after prefix: String) -> Substring? {
        guard text.utf8.starts(with: prefix.utf8) else { return nil }
        let end = text.utf8.index(text.startIndex, offsetBy: prefix.utf8.count)
        guard end.samePosition(in: text) != nil else { return nil }
        return text[end...]
    }

    private static func key(_ word: Substring) -> String {
        word.trimmingCharacters(in: .punctuationCharacters).lowercased()
    }

    private static func firstWords(_ text: String) -> [String] {
        text.split(maxSplits: 3, whereSeparator: \.isWhitespace).prefix(3).map(key)
    }

    // Keep the first word on screen until the final edit. A changed
    // inflection needs both a neighbour from the original phrase and
    // agreement between two new observations. A pause alone isn't evidence.
    private func canResumeOpening(_ text: String) -> Bool {
        guard opening.count >= 2, let initialAgreement,
              opening[0] == Self.key(confirmedSource[...]) else { return false }
        func changedEnding(_ old: String, _ new: String) -> Bool {
            old.count >= 3 && old != new && old.allSatisfy(\.isLetter) && new.last?.isLetter == true
                && old.dropLast() == new.dropLast()
        }
        let current = Self.firstWords(text)
        guard current.count >= 2, changedEnding(opening[0], current[0]) else { return false }
        let required = opening[1] == current[1] ? 2 : 3
        guard opening.count >= required, current.count >= required,
              current[required - 1].count >= 3, current[required - 1].allSatisfy(\.isLetter),
              Self.firstWords(initialAgreement).prefix(required) == current.prefix(required) else { return false }
        return required == 2 || (changedEnding(opening[1], current[1]) && opening[2] == current[2])
    }

    // A recognizer can retract a whole suffix of its first guess. Keep
    // the on-screen spelling until the final edit, but resume at the
    // shorter word boundary after two hypotheses agree on its neighbour.
    private func shorterOpening(in agreement: String) -> String? {
        guard !confirmed.isEmpty, confirmed == confirmedSource,
              confirmed.allSatisfy(\.isLetter) else { return nil }
        let words = agreement.split(maxSplits: 2, whereSeparator: \.isWhitespace)
        guard words.count >= 2 else { return nil }
        let first = Self.key(words[0])
        let second = Self.key(words[1])
        guard first.count >= 4, first.allSatisfy(\.isLetter),
              second.count >= 2, second.allSatisfy(\.isLetter),
              confirmed.lowercased().hasPrefix(first), confirmed.lowercased() != first else { return nil }
        return first
    }

    // A revision can shift earlier words. Only resume after a matching
    // phrase, never at an estimated word count or inside a corrected word.
    private func extendingPreview(_ next: String) -> String? {
        if let growth = Self.suffix(of: next, after: confirmed) { return growth.isEmpty ? nil : next }
        if let growth = Self.suffix(of: next, after: confirmedSource) {
            return growth.isEmpty ? nil : confirmed + growth
        }
        let anchor = confirmedSource.split(whereSeparator: \.isWhitespace).suffix(2).map(Self.key)
        let words = next.split(whereSeparator: \.isWhitespace)
        guard !anchor.isEmpty, !anchor.contains(""), words.count > anchor.count else { return nil }
        let matches = words.indices.filter { index in
            index + 1 >= anchor.count && words[...index].suffix(anchor.count).map(Self.key) == anchor
        }
        let index: Int
        if matches.isEmpty, anchor.count == 1, let revisedOpening,
           Self.key(words[0]) == revisedOpening {
            guard !words.dropFirst().contains(where: { Self.key($0) == revisedOpening }),
                  let boundary = words[0].lastIndex(where: \.isLetter) else { return nil }
            // Keep punctuation after the new word (e.g. the spoken comma).
            return confirmed + next[next.index(after: boundary)...]
        } else if matches.isEmpty, anchor.count == 1, canResumeOpening(next) {
            let first = Self.key(words[0])
            guard !words.dropFirst().contains(where: { Self.key($0) == first }) else { return nil }
            index = 0
        } else {
            guard matches.count == 1, let match = matches.first,
                  anchor.count > 1 || match == 0, match + 1 < words.count else { return nil }
            index = match
        }
        var start = confirmed.last?.isWhitespace == true ? words[index + 1].startIndex : words[index].endIndex
        // Keep the punctuation attached to a line break. A web editor can
        // then receive the complete addition without selecting the draft.
        if next[start] == "\n", confirmed.last?.isPunctuation == false {
            while start > words[index].startIndex {
                let before = next.index(before: start)
                guard ".,!?;:…".contains(next[before]) else { break }
                start = before
            }
        }
        return confirmed + next[start...]
    }

    mutating func completeWrite(_ result: DictationDestination.PreviewResult) {
        guard let pending else { return }
        self.pending = nil
        switch result {
        case .skippedForModifiers:
            // No write was attempted. Wait for key release on the existing
            // preview loop, including when the speaker is now silent.
            if settleAt == nil { settleAt = .now.advanced(by: .milliseconds(100)) }
        case .skippedForSelection, .stoppedBeforeWrite: return
        case .confirmed:
            confirmed = pending.displayed
            confirmedSource = pending.source
            if initialAgreement != nil, confirmed.contains(where: \.isWhitespace) {
                initialAgreement = nil
                opening = []
            }
        case .interrupted: interrupted = true
        }
    }

    mutating func completeWrite(_ success: Bool) {
        completeWrite(success ? .confirmed : .interrupted)
    }
}
