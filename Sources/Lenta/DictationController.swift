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
    private var recipientPID: pid_t?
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
        guard !busy, let decoder else { return }
        stopForPrivacy()
        do { try escape.register(KeyBinding(code: UInt16(kVK_Escape), modifiers: 0, key: "Esc")) }
        catch { showError(error.localizedDescription); return }
        busy = true
        starting = true
        let source = NSWorkspace.shared.frontmostApplication
        let originalPID = source?.processIdentifier
        // Keep the original application for history exclusions even after
        // leaving its editor. Never retarget insertion to the new app.
        beginHistory(source, secure: IsSecureEventInputEnabled())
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
                let field = await DictationDestination.capture(expectedPID: originalPID) { [weak self] in
                    guard !Task.isCancelled else { return }
                    self?.stopForPrivacy()
                }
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
            // finalization as the microphone key, including history.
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
    // Keep recording for history, but stop displaying words across apps.
    private func leaveRecipient() {
        guard recipientMonitor != nil else { return }
        recipientPID = nil
        recipientMonitor = nil
        captureTask?.cancel()
        captureTask = nil
        partialTask?.cancel()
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
                    guard let target = self.destination else { continue }
                    let webPreview = target.webEditor ? target.previewText(words) : nil
                    guard self.draft.observe(words, preview: webPreview,
                                            modifiersHeld: DictationDestination.modifiersHeld),
                          let preview = self.draft.pendingPreview else { continue }
                    let previous = self.draft.confirmed
                    let result = await target.updatePreview(from: previous, to: preview) {
                        !Task.isCancelled && self.destination != nil && self.recipientIsActive && self.checkSession()
                    }
                    guard !Task.isCancelled else { return }
                    self.draft.completeWrite(result)
                    guard result != .interrupted else {
                        if !target.stillFocused { self.leaveRecipient() }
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
        let preview = draft.pendingPreview == nil ? nil : partialTask
        if preview == nil { partialTask?.cancel() }
        recorder.stop()
        self.recorder = nil
        if !recipientIsActive { leaveRecipient() }
        indicate(L10n.tr("Распознавание текста…"), processing: true)
        pending = Task {
            let text = try? await recognition.value
            guard !Task.isCancelled else { return }
            await captureTask?.value
            guard !Task.isCancelled else { return }
            await preview?.value
            guard !Task.isCancelled, checkSession() else { return }
            partialTask = nil
            guard let text, !text.isEmpty else {
                let draft = self.draft.lastNonempty
                if draft.isEmpty { showError(L10n.tr("Не удалось распознать речь.")) }
                else { complete(draft) }
                return
            }
            guard !recorder.failed else {
                complete(text)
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
            // A missing acknowledgement can mean the editor already
            // accepted the text. Do not retry or take focus to show a copy.
            if let target, !draft.interrupted, active(), let insertion = target.finalText(text) {
                if draft.confirmed.isEmpty {
                    _ = await target.insert(insertion, sessionActive: active)
                } else {
                    _ = await target.updateDraft(from: draft.confirmed, to: insertion, sessionActive: active)
                }
            }
            guard !Task.isCancelled, checkSession() else { return }
            complete(text)
        }
    }

    func beginHistory(_ source: NSRunningApplication?, secure: Bool) {
        historyWriter = secure ? nil : source.flatMap { makeHistoryWriter?($0) }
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
    // On the web, the decoder can revise an earlier word while the editor
    // still contains its first spelling. Advance both only on acknowledgement.
    private(set) var pendingPreview: String?
    private var confirmedTranscript = ""

    mutating func observe(_ words: String, preview: String? = nil, modifiersHeld: Bool = false) -> Bool {
        let displayed = preview ?? words
        guard !interrupted, pendingPreview == nil, !displayed.isEmpty else { return false }
        // A web preview flattens line breaks. Keep the original transcript
        // for history even when its visible form didn't change.
        let previous = lastNonempty
        lastNonempty = words
        // No write has been attempted. Keep the final insertion eligible
        // while a keyboard shortcut temporarily prevents inline updates.
        guard !modifiersHeld, !confirmed.utf16.elementsEqual(displayed.utf16) else { return false }
        if let preview {
            pendingPreview = extendingWebPreview(preview, previous: previous)
        } else {
            pendingPreview = displayed
        }
        return pendingPreview != nil
    }

    // While recording, Chromium would visibly select each corrected tail.
    // Keep the actual prefix intact until finish() applies the final text.
    private func extendingWebPreview(_ next: String, previous: String) -> String? {
        guard !confirmed.isEmpty else { return next }
        func suffix(after prefix: String) -> Substring? {
            guard next.utf8.starts(with: prefix.utf8) else { return nil }
            let end = next.utf8.index(next.startIndex, offsetBy: prefix.utf8.count)
            guard end.samePosition(in: next) != nil else { return nil }
            return next[end...]
        }
        if suffix(after: confirmed) != nil { return next }
        let confirmedSource = DictationDestination.webPreview(confirmedTranscript)
        if let growth = suffix(after: confirmedSource) {
            return growth.isEmpty ? nil : confirmed + growth
        }
        // A spoken line command may collapse several speculative words
        // into one LF. Resume with the first word of the new line.
        if previous.last == "\n", !confirmedTranscript.utf8.starts(with: previous.utf8),
           lastNonempty.utf8.starts(with: previous.utf8),
           let growth = suffix(after: DictationDestination.webPreview(previous)), growth.first == " " {
            return confirmed + growth
        }

        // After a revision, resume at a word boundary. Never splice the
        // ending of a revised word onto a different spelling or replay a
        // tail that was retracted and then moved by an earlier insertion.
        let before = confirmedSource.split(whereSeparator: \.isWhitespace)
        let after = next.split(whereSeparator: \.isWhitespace)
        guard let last = before.last, after.count > before.count else { return nil }
        var first = before.count
        func key(_ word: Substring) -> String {
            word.trimmingCharacters(in: .punctuationCharacters).lowercased()
        }
        let anchor = key(last)
        if !anchor.isEmpty, let shifted = after[first...].lastIndex(where: { key($0) == anchor }) {
            first = shifted + 1
        }
        guard first < after.count else { return nil }
        let start = confirmed.last?.isWhitespace == true ? after[first].startIndex : after[first - 1].endIndex
        return confirmed + next[start...]
    }

    mutating func completeWrite(_ result: DictationDestination.PreviewResult) {
        guard let pendingPreview else { return }
        self.pendingPreview = nil
        switch result {
        case .skippedForModifiers, .skippedForSelection: return
        case .confirmed:
            confirmed = pendingPreview
            confirmedTranscript = lastNonempty
        case .interrupted: interrupted = true
        }
    }

    mutating func completeWrite(_ success: Bool) {
        completeWrite(success ? .confirmed : .interrupted)
    }
}
