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
    private var displaySleeping = false

    func setDisplaySleeping(_ sleeping: Bool) {
        guard displaySleeping != sleeping else { return }
        displaySleeping = sleeping
        if sleeping {
            reconcileHealthTimer()
            stop()
        } else if started {
            update()
        }
    }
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
        guard started && !displaySleeping && enabled && hasWheelEffect else {
            healthTimer?.invalidate()
            healthTimer = nil
            return
        }
        guard healthTimer == nil else { return }
        healthTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.healthTimerActive else { return }
                self.update(healthCheck: true)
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
    func update() { update(healthCheck: false) }

    private func update(healthCheck: Bool) {
        reconcileHealthTimer()
        guard !displaySleeping else { return }
        guard enabled else { sessionDeclined = false; declinedTap = nil; stop(); setStatus(L10n.tr("Выключено")); return }
        guard hasWheelEffect else {
            sessionDeclined = false; declinedTap = nil; stop(); setStatus(L10n.tr("Включите реверс или плавность")); return
        }
        let target: WheelInputTap.Target?
        if #available(macOS 27.3, *) {
            let full = WheelInputTap.Target.hasFrameAccess(.read())
            if !full { sessionDeclined = false }
            if full && !sessionDeclined {
                if activate(nil, session: WheelInputTap.Session(), healthCheck: healthCheck) { return }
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
        _ = activate(target, session: nil, healthCheck: healthCheck)
    }

    private func activate(_ target: WheelInputTap.Target?, session: WheelInputTap.Session?, healthCheck: Bool) -> Bool {
        if inputTap?.target != target { stop() }
        let options = inputOptions(target: target, healthCheck: healthCheck)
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
    private struct InputSnapshot {
        let target: WheelInputTap.Target?
        let options: WheelInputTap.Options
        let applications: [NSRunningApplication]
        let pids: [Int32]

        // Automatic termination may change an existing object's PID without
        // replacing the workspace array, including transitions to/from -1.
        func hasStablePIDs(excluding ownPID: Int32) -> Bool {
            guard applications.count == pids.count else { return false }
            for i in applications.indices {
                let app = applications[i]
                let pid = app.processIdentifier
                guard pid == pids[i] else { return false }
                // The builder omits our own PID and invalid process entries.
                // Neither can be a wheel recipient. PID changes still invalidate
                // the cache even when a dormant process becomes active again.
                guard pid > 0, pid != ownPID else { continue }
                guard app.isTerminated == !options.running.contains(pid) else { return false }
            }
            return true
        }

        func matches(_ current: [NSRunningApplication], excluding ownPID: Int32) -> Bool {
            // Workspace often returns the same array. Even then, validate mutable
            // process state against the PID values captured when building options.
            if current == applications { return hasStablePIDs(excluding: ownPID) }
            // Reordering and transient invalid entries need a membership check.
            var remaining = options.running
            for app in current {
                let pid = app.processIdentifier
                guard pid > 0, pid != ownPID, !app.isTerminated else { continue }
                guard options.applications[pid] == app, remaining.remove(pid) != nil else { return false }
            }
            return remaining.isEmpty
        }
    }

    private var cachedInput: InputSnapshot?
    private var workspaceObservation: NSKeyValueObservation?
    private var lastWorkspaceRead: ContinuousClock.Instant?
    private(set) var workspaceReads = 0
    private(set) var workspaceCacheHits = 0
    private(set) var inputSnapshotBuilds = 0

    func invalidateWorkspaceSnapshot() {
        lastWorkspaceRead = nil
    }

    func inputOptions(target: WheelInputTap.Target?, healthCheck: Bool = false) -> WheelInputTap.Options {
        let workspace = NSWorkspace.shared
        let frontPID = workspace.frontmostApplication?.processIdentifier
        guard target == nil else {
            workspaceObservation = nil
            invalidateWorkspaceSnapshot()
            return inputOptions(target: target, healthCheck: healthCheck, frontPID: frontPID, applications: [])
        }
        // File panels can launch without activating an app. Watch the full
        // list and retain a bounded rescan even when no notification arrives.
        if workspaceObservation == nil {
            workspaceObservation = workspace.observe(\.runningApplications, options: []) { [weak self] _, _ in
                DispatchQueue.main.async { self?.invalidateWorkspaceSnapshot() }
            }
        }
        let now = ContinuousClock.now
        if healthCheck, let lastWorkspaceRead, now - lastWorkspaceRead < .seconds(10),
           let cachedInput, cachedInput.target == nil, cachedInput.options.frontPID == frontPID {
            // A modern session tap verifies the actual process before each
            // event and each posted frame. A stale PID falls back to native
            // scrolling until workspace invalidation or the bounded rescan.
            // Legacy taps don't have that guard and must check all PIDs.
            if #available(macOS 27.3, *) {
                workspaceCacheHits += 1
                return cachedInput.options
            } else if cachedInput.hasStablePIDs(excluding: ProcessInfo.processInfo.processIdentifier) {
                workspaceCacheHits += 1
                return cachedInput.options
            }
            // Never validate the same known-stale snapshot twice.
            self.cachedInput = nil
        }
        workspaceReads += 1
        lastWorkspaceRead = now
        return inputOptions(target: nil, healthCheck: healthCheck, frontPID: frontPID,
                            applications: workspace.runningApplications)
    }

    func inputOptions(target: WheelInputTap.Target?, healthCheck: Bool,
                      frontPID: Int32?, applications: [NSRunningApplication]) -> WheelInputTap.Options {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        // File panels can appear or disappear without an activation notification.
        // Compare process identities, not just PIDs, before reusing a session snapshot.
        if healthCheck, let cachedInput, cachedInput.target == target,
           cachedInput.options.frontPID == frontPID,
           target != nil || cachedInput.matches(applications, excluding: ownPID) {
            return cachedInput.options
        }

        var options = WheelInputTap.Options(reverse: reverse, smooth: smooth, response: response, speed: speed,
            minimumStep: minimumStep, frontPID: frontPID, running: [], excluded: [],
            displays: target?.canPostFrames == false ? [] : displays)
        var pids: [Int32] = []
        if let target {
            options.running.insert(target.pid)
            if excludesWheel(for: target.bundleID) { options.excluded.insert(target.pid) }
            options.profiles[target.pid] = effectiveWheelProfile(for: target.bundleID)
        } else {
            let hasExclusions = !excludedBundleIDs.isEmpty
            let hasOverrides = !applicationProfiles.isEmpty
            // Before adding any entries, profile(for:) returns the tap's default.
            // Acceleration and temporary precision may require an explicit profile.
            let inherited = effectiveWheelProfile(for: nil)
            let needsExplicitProfile = inherited != options.profile(for: ownPID)
            pids.reserveCapacity(applications.count)
            options.applications.reserveCapacity(applications.count)
            options.running.reserveCapacity(applications.count)
            if hasOverrides || needsExplicitProfile { options.profiles.reserveCapacity(applications.count) }
            for app in applications {
                let pid = app.processIdentifier
                pids.append(pid)
                guard pid > 0, pid != ownPID, !app.isTerminated else { continue }
                options.applications[pid] = app
                options.running.insert(pid)
                let bundle = hasExclusions || hasOverrides ? app.bundleIdentifier : nil
                if hasExclusions, excludesWheel(for: bundle) { options.excluded.insert(pid) }
                if hasOverrides {
                    options.profiles[pid] = effectiveWheelProfile(for: bundle)
                } else if needsExplicitProfile {
                    options.profiles[pid] = inherited
                }
            }
        }
        inputSnapshotBuilds += 1
        cachedInput = InputSnapshot(target: target, options: options, applications: applications, pids: pids)
        return options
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
        workspaceObservation = nil
        invalidateWorkspaceSnapshot()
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
        cachedInput = nil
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
