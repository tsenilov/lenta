import AppKit
import ApplicationServices
import Combine
import QuartzCore
import LentaCore

/// Controls scroll wheel input through Quartz events.
@MainActor final class MouseScrollController: NSObject, ObservableObject {
    @Published var enabled = false {
        didSet {
            save()
            update()
        }
    }
    @Published var reverse = true { didSet { save(); resetMotion(); update() } }
    @Published var smooth = true { didSet { save(); resetMotion(); update() } }
    @Published var response = WheelTuning.response { didSet { save(); resetMotion() } }
    @Published var speed = WheelTuning.speed { didSet { save(); resetMotion() } }
    @Published var minimumStep = WheelTuning.minimumStep { didSet { save(); resetMotion() } }
    @Published var acceleratesSeries = false { didSet { save(); resetMotion() } }
    @Published var temporarilyPrecise = false { didSet { resetMotion(); update() } }
    @Published var applicationProfiles: [String: ApplicationWheelProfile] = [:] {
        didSet {
            defaults.set(applicationProfiles.mapValues(\.rawValue), forKey: "mouse.applicationProfiles")
            resetMotion(); update()
        }
    }
    @Published var excludedApps = "" {
        didSet {
            excludedBundleIDs = ClipboardSourceGate.exclusions(excludedApps)
            save(); resetMotion(); update()
        }
    }
    private var excludedBundleIDs = Set<String>()
    private let defaults: UserDefaults
    var duration: Double {
        get { WheelTuning.duration(forResponse: response) }
        set { response = WheelTuning.response(forDuration: newValue) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "mouse.enabled")
        reverse = defaults.object(forKey: "mouse.reverse") as? Bool ?? true
        smooth = defaults.object(forKey: "mouse.smooth") as? Bool ?? true
        let savedResponse = defaults.object(forKey: "mouse.response") as? Double
        let savedSpeed = defaults.object(forKey: "mouse.speed") as? Double
        let savedStep = defaults.object(forKey: "mouse.minimumStep") as? Double
        let savedExclusions = defaults.string(forKey: "mouse.excluded") ?? ""
        excludedApps = savedExclusions
        excludedBundleIDs = ClipboardSourceGate.exclusions(savedExclusions)
        acceleratesSeries = defaults.bool(forKey: "mouse.acceleratesSeries")
        applicationProfiles = (defaults.dictionary(forKey: "mouse.applicationProfiles") ?? [:]).compactMapValues {
            ($0 as? String).flatMap(ApplicationWheelProfile.init(rawValue:))
        }
        let fresh = savedResponse == nil && savedSpeed == nil && savedStep == nil
        let balanced = WheelPreset.balanced.tuning
        response = savedResponse ?? (fresh ? balanced.response : WheelTuning.response)
        speed = savedSpeed ?? (fresh ? balanced.speed : WheelTuning.speed)
        minimumStep = savedStep ?? (fresh ? balanced.minimumStep : WheelTuning.minimumStep)
        super.init()
        save()
    }

    func restoreWheelDefaults() {
        reverse = true
        applyPreset(.balanced)
    }

    @Published private(set) var status = L10n.tr("Выключено")
    private var inputTap: WheelInputTap?
    private var declinedTap: WheelInputTap.Target?
    private var sessionDeclined = false
    func reversesLocalWheel(for bundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        enabled && !excludesWheel(for: bundleID) && effectiveWheelProfile(for: bundleID).reverse
    }
    private var framePump: WheelFramePump?
    private func prepareFrames(for target: WheelInputTap.Target?, session: WheelInputTap.Session?) -> WheelFramePump {
        if let framePump { return framePump }
        let pump = WheelFramePump(post: { event, pid in
            if #available(macOS 27.3, *), (session?.canPost(to: pid) ?? target?.canDeliverFrame(to: pid)) != true { return false }
            event.postToPid(pid)
            return true
        }, failed: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if #available(macOS 27.3, *) {
                    // A change of recipient or grant cancels this burst only.
                    guard self.inputTap?.target == target else { return }
                    self.update()
                    return
                }
                self.smooth = false
                self.status = L10n.tr("Плавность отключена из-за ошибки. Обычная прокрутка работает.")
            }
        })
        framePump = pump
        return pump
    }
    deinit {
        healthTimer?.invalidate()
        inputTap?.shutdown()
        framePump?.shutdown()
    }
    private var clockScreen: CGDirectDisplayID?
    private var activationObserver: NSObjectProtocol?
    private var healthTimer: Timer?
    private var started = false
    nonisolated static let marker: Int64 = 0x4C454E544153

    func start() {
        update()
        guard !started else { return }
        started = true
        reconcileHealthTimer()
        NotificationCenter.default.addObserver(self, selector: #selector(applicationsChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationsChanged), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationsChanged), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.enabled else { return }
                self.resetMotion(); self.update()
            }
        }
    }

    var hasWheelEffect: Bool {
        reverse || smooth || applicationProfiles.values.contains { $0 == .reverseOnly || $0.preset?.tuning.smooth == true }
    }
    var healthTimerActive: Bool { healthTimer?.isValid == true }

    private func reconcileHealthTimer() {
        guard started && enabled && hasWheelEffect else {
            healthTimer?.invalidate()
            healthTimer = nil
            return
        }
        guard healthTimer == nil else { return }
        healthTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.healthTimerActive else { return }
                self.update()
            }
        }
        healthTimer?.tolerance = 0.5
    }

    private func setStatus(_ value: String) {
        if status != value { status = value }
    }
    @objc private func applicationsChanged() { update() }
    @objc private func woke() {
        sessionDeclined = false
        declinedTap = nil
        stop(); framePump?.shutdown(); framePump = nil; clockScreen = nil
        update()
    }
    func update() {
        reconcileHealthTimer()
        guard enabled else { sessionDeclined = false; declinedTap = nil; stop(); setStatus(L10n.tr("Выключено")); return }
        guard hasWheelEffect else {
            sessionDeclined = false; declinedTap = nil; stop(); setStatus(L10n.tr("Включите реверс или плавность")); return
        }
        let target: WheelInputTap.Target?
        if #available(macOS 27.3, *) {
            let full = WheelInputTap.Target.hasFrameAccess(.read())
            if !full { sessionDeclined = false }
            if full && !sessionDeclined {
                if activate(nil, session: WheelInputTap.Session()) { return }
                // Do not retry a refused global tap on every health tick.
                sessionDeclined = true
            }
            guard let app = NSWorkspace.shared.frontmostApplication, let destination = PastePermission.Target(app) else {
                stop()
                // Preserve a denial while the user opens Lenta's settings.
                if declinedTap == nil { setStatus(L10n.tr("Прокрутка в разрешённых приложениях")) }
                return
            }
            guard !excludesWheel(for: destination.bundleID),
                  PastePermission.isAuthorized(for: destination.bundleID) else {
                stop()
                declinedTap = nil
                setStatus(L10n.tr("Прокрутка в разрешённых приложениях"))
                return
            }
            target = WheelInputTap.Target(application: app, pid: app.processIdentifier, bundleID: destination.bundleID,
                                          canPostFrames: full)
            guard target != declinedTap else { return }
        } else {
            guard PastePermission.Snapshot.read().legacyAllowed else {
                stop(); setStatus(L10n.tr("Нужен Универсальный доступ")); return
            }
            target = nil
        }
        _ = activate(target, session: nil)
    }

    private func activate(_ target: WheelInputTap.Target?, session: WheelInputTap.Session?) -> Bool {
        if inputTap?.target != target { stop() }
        let options = inputOptions(target: target)
        if let inputTap {
            guard inputTap.update(options) else { tapUnavailable(target); return false }
            return true
        }
        let frames = target?.canPostFrames == false ? nil : prepareFrames(for: target, session: session)
        if frames != nil {
            selectScreen(NSScreen.main.flatMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value })
        }
        let input = WheelInputTap(options: options, target: target, frames: frames, session: session, screenChanged: { [weak self] id in
            Task { @MainActor [weak self] in self?.selectScreen(id) }
        })
        guard input.start() else {
            input.shutdown()
            tapUnavailable(target)
            return false
        }
        declinedTap = nil
        inputTap = input
        setStatus(L10n.tr("Работает · только колесо мыши"))
        return true
    }
    private func tapUnavailable(_ target: WheelInputTap.Target?) {
        stop()
        // A scoped AX grant does not guarantee that this tap is permitted.
        // Wait for a change of external app or grant before retrying.
        declinedTap = target
        setStatus(L10n.tr("macOS не разрешила обработку колеса. Работает системная прокрутка."))
    }
    func excludesWheel(for bundleID: String?) -> Bool {
        bundleID.map { excludedBundleIDs.contains($0.lowercased()) } ?? false
    }
    private func inputOptions(target: WheelInputTap.Target?) -> WheelInputTap.Options {
        if let target {
            return WheelInputTap.Options(reverse: reverse, smooth: smooth, response: response, speed: speed, minimumStep: minimumStep,
                frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier, running: [target.pid],
                excluded: excludesWheel(for: target.bundleID) ? [target.pid] : [], displays: target.canPostFrames ? displays : [],
                profiles: [target.pid: effectiveWheelProfile(for: target.bundleID)])
        }
        let apps = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.processIdentifier > 0 && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        let applications = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { _, latest in latest })
        return WheelInputTap.Options(reverse: reverse, smooth: smooth, response: response, speed: speed, minimumStep: minimumStep,
            frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            running: Set(apps.map(\.processIdentifier)), excluded: Set(apps.filter { excludesWheel(for: $0.bundleIdentifier) }.map(\.processIdentifier)),
            displays: displays, applications: applications,
            profiles: applications.mapValues { effectiveWheelProfile(for: $0.bundleIdentifier) })
    }
    private var displays: [WheelInputTap.Display] {
        NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
            return WheelInputTap.Display(id: id, bounds: CGDisplayBounds(id))
        }
    }
    private func selectScreen(_ id: CGDirectDisplayID?) {
        guard enabled, let frames = framePump, clockScreen != id || !frames.hasDisplayClock,
              let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }) ?? NSScreen.main else { return }
        frames.install(screen.displayLink(target: frames, selector: #selector(WheelFramePump.displayFrame(_:))))
        clockScreen = id
    }
    private func stop() {
        inputTap?.shutdown(); inputTap = nil; resetMotion()
        if #available(macOS 27.3, *) {
            // The poster captures the exact NSRunningApplication instance.
            framePump?.shutdown(); framePump = nil; clockScreen = nil
        }
    }
    private func save() {
        let d = defaults
        d.set(enabled, forKey: "mouse.enabled"); d.set(reverse, forKey: "mouse.reverse")
        d.set(smooth, forKey: "mouse.smooth"); d.set(response, forKey: "mouse.response")
        d.set(speed, forKey: "mouse.speed"); d.set(minimumStep, forKey: "mouse.minimumStep")
        d.set(acceleratesSeries, forKey: "mouse.acceleratesSeries")
        d.set(excludedApps, forKey: "mouse.excluded")
    }
    nonisolated static func reverseEvent(_ event: CGEvent) {
        // Quartz setters can recalculate related deltas. Read every field before any write.
        let lines: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2]
        let precise: [CGEventField] = [.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
                                      .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2]
        let lineValues = lines.map { event.getIntegerValueField($0) }
        let preciseValues = precise.map { event.getDoubleValueField($0) }
        for (field, value) in zip(lines, lineValues) {
            event.setIntegerValueField(field, value: value == Int64.min ? Int64.max : -value)
        }
        for (field, value) in zip(precise, preciseValues) {
            event.setDoubleValueField(field, value: -value)
        }
    }
    struct WheelContext {
        let window: Int64
        let flags: CGEventFlags
        let location: CGPoint

        init(window: Int64, flags: CGEventFlags, location: CGPoint) {
            self.window = window
            self.flags = flags
            self.location = location
        }

        init(event: CGEvent) {
            let receivingWindow = event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
            let windowUnderPointer = event.getIntegerValueField(.mouseEventWindowUnderMousePointer)
            self.init(window: receivingWindow == 0 ? windowUnderPointer : receivingWindow,
                      flags: event.flags, location: event.location)
        }

        func matches(_ next: WheelContext) -> Bool {
            guard window == next.window, flags == next.flags else { return false }
            // A known window keeps ownership while the pointer drifts inside it.
            // For unannotated input, retain the conservative location fallback.
            return window != 0 || hypot(location.x - next.location.x, location.y - next.location.y) < 8
        }
    }

    nonisolated static func sameContext(_ previous: CGEvent, _ next: CGEvent) -> Bool {
        WheelContext(event: previous).matches(WheelContext(event: next))
    }
    /// Independent construction using Quartz's public copy/setter APIs. Keep the
    /// original target/window context; pixel wheel events are not trackpad gestures.
    nonisolated static func makeSmoothEvent(from template: CGEvent, x: Int32, y: Int32) -> CGEvent? {
        guard let event = template.copy() else { return nil }
        event.setIntegerValueField(.eventSourceUserData,value:Self.marker)
        applyPixelDeltas(to: event, x: x, y: y)
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        return event
    }
    nonisolated static func applyPixelDeltas(to event: CGEvent, x: Int32, y: Int32) {
        event.setIntegerValueField(.scrollWheelEventIsContinuous,value:1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase,value:0)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase,value:0)
        event.setIntegerValueField(.scrollWheelEventScrollCount,value:0)
        // Quartz setters can recalculate related deltas: write points last.
        for (line,fixed,point,value) in [
            (CGEventField.scrollWheelEventDeltaAxis1,CGEventField.scrollWheelEventFixedPtDeltaAxis1,CGEventField.scrollWheelEventPointDeltaAxis1,y),
            (.scrollWheelEventDeltaAxis2,.scrollWheelEventFixedPtDeltaAxis2,.scrollWheelEventPointDeltaAxis2,x),
            (.scrollWheelEventDeltaAxis3,.scrollWheelEventFixedPtDeltaAxis3,.scrollWheelEventPointDeltaAxis3,Int32(0))
        ] {
            event.setIntegerValueField(line,value:Int64((Double(value)/10).rounded()))
            event.setDoubleValueField(fixed,value:Double(value)/10)
            event.setDoubleValueField(point,value:Double(value))
        }
    }
    private func resetMotion() {
        framePump?.cancel()
        if let inputTap { inputTap.update(inputOptions(target: inputTap.target), reset: true) }
    }
    func stopForTermination() {
        started = false
        reconcileHealthTimer()
        stop()
        framePump?.shutdown(); framePump = nil; clockScreen = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

}
